import CryptoKit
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

/// Zooms and moves around in a picture. At its own size a drag sideways turns to the next one, on a touch screen.
private struct Zoomable: ViewModifier {
    let page: String
    var doubleTap = true
    let turn: (Int) -> Void
    var tap: (() -> Void)?
    var dismiss: (() -> Void)?
    @State private var zoom = Zoom()
    #if os(iOS)
    @Environment(\.coverHold) private var hold
    #endif

    func body(content: Content) -> some View {
        content
            .scaleEffect(zoom.scale).offset(zoom.offset)
            .modifier(ZoomGestures(zoom: $zoom, doubleTap: doubleTap, dragged: Platform.isMac ? nil : dragged, tap: tap))
            .onChange(of: page) { zoom = Zoom() }
            #if os(iOS)
            .onChange(of: zoom.scale > 1) { _, isZoomed in hold?.isOn = isZoomed }
            #endif
    }

    private func dragged(_ way: CGSize, _ thrown: CGSize?) {
        guard thrown != nil else { return }
        if abs(way.width) > abs(way.height) { if abs(way.width) > 50 { turn(way.width < 0 ? 1 : -1) } } else if way.height > 90 { dismiss?() }
    }
}

/// The photo that's looked at and the ones next to it. Only these stay in memory, and what's on its way for any other stops.
@MainActor @Observable
final class NearPhotos {
    /// A photo at one width.
    struct Copy: Hashable { let id: String, width: Int, url: URL }

    /// The sharpest there is of each so far, and the width it stands for.
    private(set) var here: [String: (image: CGImage, width: Int, url: URL)] = [:]
    @ObservationIgnored private var coming: [Copy: Task<Void, Never>] = [:]
    @ObservationIgnored private var latest = (id: "", since: ContinuousClock.now)
    private let fetch: @Sendable (URL) async -> CGImage?

    /// Unlike a picture that waits in the loader's line, one that's fetched like this stops as soon as nobody needs it.
    init(fetch: @escaping @Sendable (URL) async -> CGImage? = { url in
        guard let data = await ImageLoader.shared.data(url), !Task.isCancelled else { return nil }
        return ImageLoader.decode(data, maxPixels: ImageLoader.screen)
    }) { self.fetch = fetch }

    /// Brings a photo, one copy after the other, and then the ones next to it. What doesn't come is asked for again for as long as someone looks.
    /// - Parameters:
    ///   - first: a small copy to look at meanwhile.
    ///   - next: the ones next to it. They stay when they're here already, also when they aren't to be fetched.
    func look(at copies: [Copy], first: Copy, next: [Copy], fetchesNext: @autoclosure () -> Bool = true) async {
        let id = first.id, near = Set([id] + next.map(\.id))
        if !here.keys.allSatisfy(near.contains) { here = here.filter { near.contains($0.key) } }
        // Until the photo itself is in, everything else would only hold it up.
        let wanted = Set([first] + copies + (has(copies[0]) ? next : []))
        for (copy, task) in coming where !wanted.contains(copy) { stop(copy, task) }
        if id != latest.id {
            let isFlicking = latest.since.duration(to: .now) < .milliseconds(250) && !latest.id.isEmpty
            latest = (id, .now)
            // The server would make a picture of every photo that's only flicked past.
            if isFlicking, !has(copies[0]) { try? await Task.sleep(for: .milliseconds(150)) }
        }
        var pause = 2.0
        while !Task.isCancelled {
            if here[id] == nil { start(first) }
            var isIn = true
            for copy in copies where isIn && !Task.isCancelled { isIn = await bring(copy) }
            for copy in next where !Task.isCancelled && fetchesNext() { await bring(copy) }
            if isIn { return }
            try? await Task.sleep(for: .seconds(pause))
            pause = min(60, pause * 2)
        }
    }

    /// The place a slideshow goes on to: the next photo, once it's in and this one was there for a while. After the last one it starts over.
    /// One that doesn't come is passed over. It's tried again first the next time, so after an outage it goes on where it was.
    func next(after place: Int, of count: Int, stay: Duration = .seconds(5), copy: (Int) -> Copy) async -> Int? {
        let end = ContinuousClock.now + stay
        var reach = 1
        await bring(copy(place))
        while !Task.isCancelled {
            var next: Int?
            for place in (1 ... reach).map({ (place + $0) % count }) where next == nil && !Task.isCancelled { if await bring(copy(place)) { next = place } }
            if let next { try? await Task.sleep(until: end, clock: .continuous); return Task.isCancelled ? nil : next }
            try? await Task.sleep(for: stay)
            reach = min(reach + 1, 20, max(1, count - 1))
        }
        return nil
    }

    /// Keeps what a card has shown of a photo already.
    func keep(_ image: CGImage, as copy: Copy) { if here[copy.id] == nil { here[copy.id] = (image, copy.width, copy.url) } }

    func stop() { for (copy, task) in coming { stop(copy, task) } }

    private func stop(_ copy: Copy, _ task: Task<Void, Never>) {
        task.cancel()
        coming[copy] = nil
    }

    private func has(_ copy: Copy) -> Bool { here[copy.id].map { $0.width >= copy.width } ?? false }

    /// - Returns: Whether the photo is here now, at least as sharp as this copy.
    @discardableResult private func bring(_ copy: Copy) async -> Bool {
        if !has(copy) { await start(copy).value }
        return has(copy)
    }

    @discardableResult private func start(_ copy: Copy) -> Task<Void, Never> {
        if let task = coming[copy] { return task }
        let task = Task {
            let asked = ContinuousClock.now, image = await fetch(copy.url)
            guard !Task.isCancelled else { return }
            coming[copy] = nil
            guard let image else { return }
            // One that isn't as wide as it should be is the original, or fills the biggest screen from top to bottom. There's nothing sharper.
            let width = abs(image.width - copy.width) > 2 ? Int.max : copy.width
            guard width > here[copy.id]?.width ?? 0 else { return }
            Stopwatch.note("photo, \(image.width) wide")
            withAnimation(asked.duration(to: .now) < Picture.instant ? nil : Motion.arrive) { here[copy.id] = (image, width, copy.url) }
            for (other, task) in coming where other.id == copy.id && other.width <= width { stop(other, task) }
        }
        coming[copy] = task
        return task
    }
}

/// A photo that gets sharper in its place. The better copy fades in over the one before.
private struct SharpeningPhoto: View {
    let photo: (image: CGImage, width: Int)?
    var body: some View {
        ZStack {
            if let photo {
                Image(decorative: photo.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .id(photo.width).transition(.held(Motion.seconds)).zIndex(Double(photo.width))
            }
        }
    }
}

struct PhotoViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.displayScale) private var scale
    let show: PhotoShow
    @State private var photos = NearPhotos()
    @State private var isZoomed = false
    @State private var controlsVisible = true
    @State private var isPlaying = false
    @State private var hideTask: Task<Void, Never>?

    private var item: Item { show.items[show.index] }

    var body: some View {
        ZStack {
            Color.black
            if let client = model.client {
                let copies = [fitting(item, client)] + (isZoomed ? [copy(item, 3840, client)] : [])
                SharpeningPhoto(photo: photos.here[item.id].map { ($0.image, $0.width) } ?? glance(item, client).map { ($0.image, $0.copy.width) })
                    .id(item.id).transition(.opacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).width > $0.size.width * 1.01 } action: { isZoomed = $0 }
                    .modifier(Zoomable(page: item.id, turn: step, tap: toggle, dismiss: close))
                    .task(id: copies) {
                        if let glance = glance(item, client) { photos.keep(glance.image, as: glance.copy) }
                        let ahead = isPlaying ? (show.index + 1) % show.items.count : show.index + 1
                        let next = [ahead, show.index - 1].filter(show.items.indices.contains).map { fitting(show.items[$0], client) }
                        // On a mobile connection they'd cost data for nothing, and a video in the small window needs the connection for itself.
                        await photos.look(at: copies, first: copy(item, Artwork.pixels(metrics.poster), client), next: next, fetchesNext: !model.prefetcher.isMetered && !model.playback.isVideo)
                    }
                    .task(id: isPlaying ? copies[0] : nil) {
                        guard isPlaying, let next = await photos.next(after: show.index, of: show.items.count, copy: { fitting(show.items[$0], client) }) else { return }
                        withAnimation(.easeOut(duration: next > 0 ? 0.3 : 0.4)) { model.photo?.index = next }
                    }
            }
            VStack {
                HStack(spacing: 8) {
                    IconButton("chevron.left", "Back", size: 20) { close() }
                    Text(item.title).font(.ui(19, 620)).foregroundStyle(Theme.ink).lineLimit(1).artShadow()
                    if let details, !metrics.isCompact { Text(details).font(.ui(17)).foregroundStyle(Theme.softOnArt).lineLimit(1).artShadow().padding(.leading, 6) }
                    Spacer()
                    if show.items.count > 1 {
                        Text("\(show.index + 1) of \(show.items.count)").font(.ui(17)).monospacedDigit().foregroundStyle(Theme.softOnArt).padding(.trailing, 8)
                        IconButton(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Stop the slideshow" : "Slideshow", size: 18) { isPlaying.toggle() }
                    }
                    IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 19, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
                }
                .barInsets(metrics, isFullScreen: model.isFullScreen)
                .background(alignment: .top) { LinearGradient(gradient: .eased(.black, from: 0.6, to: 0), startPoint: .top, endPoint: .bottom).frame(height: 130).allowsHitTesting(false) }
                Spacer()
                if let details, metrics.isCompact {
                    Text(details).font(.ui(17)).foregroundStyle(Theme.softOnArt).artShadow()
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, metrics.margin).padding(.bottom, metrics.safe.bottom + 16)
                }
            }
            .opacity(controlsVisible ? 1 : 0)
            if show.items.count > 1, Platform.isMac {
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
        .onDisappear {
            photos.stop()
            // So that it's sharp at once when it's opened again.
            if let last = photos.here[item.id] { ImageLoader.keep(last.image, last.url) }
        }
        #if os(iOS)
        .statusBarHidden(!controlsVisible)
        #endif
    }

    private func copy(_ item: Item, _ width: Int, _ client: JellyfinClient) -> NearPhotos.Copy {
        .init(id: item.id, width: width, url: client.imageURL(item.id, .primary, tag: item.imageTags?["Primary"], width: width, fill: false))
    }

    /// What's in memory of it, from the last time or from a card.
    private func glance(_ item: Item, _ client: JellyfinClient) -> (image: CGImage, copy: NearPhotos.Copy)? {
        for width in [3840, 2560, 1920, 1280, 900, 600, 400, 240] {
            let copy = copy(item, width, client)
            if let image = ImageLoader.cached(copy.url) { return (image, copy) }
        }
        return nil
    }

    /// The copy with as many pixels as the photo covers on this screen.
    private func fitting(_ item: Item, _ client: JellyfinClient) -> NearPhotos.Copy {
        // The server turns a photo the way the camera was held, but gives the shape it had before. So what's here of it counts first.
        let image = photos.here[item.id]?.image ?? glance(item, client)?.image
        let shape = image.map { CGFloat($0.width) / CGFloat($0.height) } ?? CGFloat(item.primaryImageAspectRatio ?? 0)
        return copy(item, Artwork.pixels(shape > 0 ? min(metrics.width, metrics.height * shape) : metrics.width, scale: scale), client)
    }

    private var details: String? {
        let date = item.premiereDate.flatMap(parseDate)?.formatted(.dateTime.day().month(.wide).year())
        let camera = item.cameraModel
        let exposure = item.exposureTime.map { $0 < 1 && $0 > 0 ? "1/\(Int((1 / $0).rounded())) s" : "\($0.formatted()) s" }
        let list = [date, camera, item.aperture.map { "f/\($0.formatted(.number.precision(.fractionLength(0 ... 1))))" }, exposure, item.isoSpeedRating.map { "ISO \($0)" }].compactMap { $0 }
        return list.isEmpty ? nil : list.joined(separator: " · ")
    }

    private func close() { withAnimation(.easeOut(duration: 0.2)) { model.photo = nil } }
    /// On a touch screen a tap shows or puts away what's over the picture. On the Mac moving the pointer does.
    private var toggle: (() -> Void)? {
        Platform.isMac ? nil : {
            guard controlsVisible else { return wake() }
            hideTask?.cancel()
            withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
        }
    }
    private func step(_ by: Int) {
        let next = show.index + by
        guard show.items.indices.contains(next) else { return }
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
                case let .pdf(document): PDFReader(document: document, place: $model.bookPlace).padding(.top, metrics.bar)
                case let .pages(files): ComicPages(files: files, place: $model.bookPlace).padding(.top, metrics.bar)
                case let .chapters(files, root): ChapterReader(id: item.id, files: files, root: root, place: $model.bookPlace).padding(.top, metrics.bar)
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
            .barInsets(metrics, isFullScreen: model.isFullScreen)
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
            // It can take a while, and the place belongs to whichever book is open by now.
            guard !Task.isCancelled, model.book?.id == item.id else { return }
            let length = switch opened { case let .pdf(document): document.pageCount; case let .pages(files): files.count; case let .chapters(files, _): files.count }
            model.bookLength = length
            model.bookPlace = min(max(0, length - 1), AppModel.savedPlace(item))
            withAnimation(Motion.arrive) { book = opened }
        } catch { if !Task.isCancelled { failure = error is JellyfinError ? error.localizedDescription : "This book can't be opened." } }
    }
}

enum BookFile {
    case pdf(PDFDocument)
    case pages([URL])
    case chapters([URL], root: URL)

    struct Unreadable: Error {}

    @MainActor static func open(_ item: Item, client: JellyfinClient) async throws -> BookFile {
        if let local = Downloads.shared.file(for: item.id) { return try await read(local) }
        let kept = KeptBooks(token: client.token), refusals = [401, 403, 404]
        var request = client.request("GET", "/Items/\(item.id)/Download"), answer: (file: URL, response: URLResponse)?
        var status: Int { (answer?.response as? HTTPURLResponse)?.statusCode ?? 0 }
        if let file = kept.file(item.id) {
            // One byte is enough to hear which file the server has now. When it can't be asked, the one from last time is still there to read.
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            request.timeoutInterval = 5
            answer = try? await URLSession.shared.download(for: request)
            try Task.checkCancellation()
            let isSame = status == 206 && KeptBooks.mark(answer?.response) == KeptBooks.mark(file)
            if status != 200, let byte = answer?.file { try? FileManager.default.removeItem(at: byte) }
            if isSame || status == 0 || status >= 500, let book = try? await read(file) { return book }
            request.setValue(nil, forHTTPHeaderField: "Range")
        }
        // A server that doesn't know about single bytes has sent all of them.
        if status != 200, !refusals.contains(status) {
            request.timeoutInterval = 120
            do { answer = try await URLSession.shared.download(for: request) } catch {
                // There's a new one, but the connection doesn't bring all of it. The one from last time is better than none.
                guard !Task.isCancelled, let file = kept.file(item.id), let book = try? await read(file) else { throw error }
                return book
            }
        }
        guard let answer, status == 200 else {
            if refusals.contains(status) { kept.remove(item.id) }
            // It said that there's a new one and then couldn't send it.
            if status >= 500, let file = kept.file(item.id), let book = try? await read(file) { return book }
            throw JellyfinError.server(status, status == 403 ? "Your account isn't allowed to download books." : "")
        }
        let full = item.path == nil ? try await client.item(item.id) : item
        let ext = ((full.path ?? "") as NSString).pathExtension.lowercased()
        let file = try kept.keep(answer.file, item.id, KeptBooks.mark(answer.response), ext.isEmpty ? "epub" : ext)
        do {
            let book = try await read(file)
            kept.remove(item.id, except: file)
            return book
        } catch {
            // One that was only closed again is still good.
            if !Task.isCancelled { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }

    @MainActor private static func read(_ file: URL) async throws -> BookFile {
        if file.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(url: file) else { throw Unreadable() }
            return .pdf(document)
        }
        // Always anew, so half of one never passes for all of it. The ones from before go, but none that's still being unpacked.
        let folder = KeptBooks.unpacked.appending(path: UUID().uuidString)
        let old = ((try? FileManager.default.contentsOfDirectory(at: KeptBooks.unpacked, includingPropertiesForKeys: nil)) ?? []).filter { !unpacking.contains($0.lastPathComponent) }
        unpacking.insert(folder.lastPathComponent)
        defer { unpacking.remove(folder.lastPathComponent) }
        do {
            let book = try await Task.detached {
                for folder in old { try? FileManager.default.removeItem(at: folder) }
                return try unpack(file, into: folder)
            }.value
            try Task.checkCancellation()
            return book
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// The folders that are being filled at the moment. There can be two, because closing a book doesn't end its unpacking.
    @MainActor private static var unpacking = Set<String>()

    /// Reads zip and rar, and refuses entries that point outside the folder.
    private nonisolated static func unpack(_ file: URL, into folder: URL) throws -> BookFile {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(macOS)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        tar.arguments = ["-xf", file.path, "-C", folder.path]
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        #else
        try Archive.unpack(file, into: folder)
        #endif
        if let chapters = epubChapters(folder), !chapters.isEmpty { return .chapters(chapters, root: folder) }
        let images = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { ["jpg", "jpeg", "png", "webp", "gif", "avif", "bmp"].contains($0.pathExtension.lowercased()) && !$0.path.contains("__MACOSX") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !images.isEmpty else { throw Unreadable() }
        return .pages(images)
    }

    /// The files of an EPUB in reading order.
    nonisolated static func epubChapters(_ folder: URL) -> [URL]? {
        guard let path = Tags.read(folder.appending(path: "META-INF/container.xml")).first(where: { $0.name == "rootfile" })?.attributes["full-path"] else { return nil }
        let package = folder.appending(path: path), base = package.deletingLastPathComponent(), tags = Tags.read(package)
        var files: [String: String] = [:]
        for tag in tags where tag.name == "item" {
            if let id = tag.attributes["id"], let href = tag.attributes["href"] { files[id] = href.removingPercentEncoding ?? href }
        }
        return tags.filter { $0.name == "itemref" }.compactMap { $0.attributes["idref"] }.compactMap { files[$0] }.map { base.appending(path: $0) }
            .filter { $0.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") && FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Books that were opened before, as the server sent them. The system empties this folder when they haven't been read for long or it needs the space.
/// Every sign-in has its own: two servers can use the same ID, and what one person may read another may not.
@MainActor struct KeptBooks {
    // On a Mac all apps share the temporary folder. Another copy of Bloom mustn't take away the book that's open in this one.
    static var root = FileManager.default.temporaryDirectory.appending(path: (Bundle.main.bundleIdentifier ?? "bloom") + ".books")
    static var unpacked: URL { root.appending(path: "open") }
    let folder: URL

    init(token: String?) {
        folder = Self.root.appending(path: SHA256.hash(data: Data((token ?? "").utf8)).map { String(format: "%02x", $0) }.joined())
    }

    /// For when someone signs out.
    func forget() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: Self.unpacked)
    }

    private func files(_ id: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(id + " ") }
    }

    /// The newest one. There can be two when a changed book was closed before it was unpacked.
    func file(_ id: String) -> URL? {
        func date(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return files(id).max { date($0) < date($1) }
    }

    /// Takes a finished download. Its name says which file on the server it was.
    func keep(_ download: URL, _ id: String, _ mark: String?, _ ext: String) throws -> URL {
        let file = folder.appending(path: "\(id) \(mark ?? "unknown").\(ext)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: download, to: file)
        return file
    }

    func remove(_ id: String, except newest: URL? = nil) {
        for file in files(id) where file.lastPathComponent != newest?.lastPathComponent { try? FileManager.default.removeItem(at: file) }
    }

    static func mark(_ file: URL) -> String { file.deletingPathExtension().lastPathComponent.split(separator: " ").last.map(String.init) ?? "" }

    /// The size and the date of the file on the server. Another file in its place has another of them, even an older one.
    static func mark(_ response: URLResponse?) -> String? {
        guard let response = response as? HTTPURLResponse, let date = response.value(forHTTPHeaderField: "Last-Modified") else { return nil }
        let size = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.map(String.init) ?? "\(response.expectedContentLength)"
        return size + "-" + date.filter { $0.isLetter || $0.isNumber }
    }
}

/// The tags of an XML file in order, without their namespaces.
private final class Tags: NSObject, XMLParserDelegate {
    private var found: [(name: String, attributes: [String: String])] = []

    static func read(_ file: URL) -> [(name: String, attributes: [String: String])] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let parser = XMLParser(data: data), tags = Tags()
        parser.delegate = tags
        parser.parse()
        return tags.found
    }

    func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?, qualifiedName _: String?, attributes: [String: String]) {
        found.append((name.split(separator: ":").last.map(String.init) ?? name, attributes))
    }
}

private struct PDFReader: PlatformViewRepresentable {
    let document: PDFDocument
    @Binding var place: Int

    /// Fits the page to the window without letting a wide window blow it up, until the reader zooms for themselves.
    #if os(macOS)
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
    #else
    final class PageView: PDFView {
        private var fitted: CGFloat = 0
        override func layoutSubviews() {
            super.layoutSubviews()
            let fit = scaleFactorForSizeToFit
            guard bounds.width > 100, fit > 0, abs(fit - fitted) > 0.001 else { return }
            minScaleFactor = fit
            maxScaleFactor = fit * 5
            if fitted == 0 || abs(scaleFactor - fitted) < 0.01 { scaleFactor = fit }
            fitted = fit
        }
    }
    #endif

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    private func make(_ context: Context) -> PDFView {
        let view = PageView()
        view.document = document
        view.displayMode = .singlePageContinuous
        view.backgroundColor = PlatformColor(Theme.background)
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak view, coordinator = context.coordinator] _ in
            MainActor.assumeIsolated {
                guard let view, let page = view.currentPage, let index = view.document?.index(for: page), coordinator.parent.place != index else { return }
                coordinator.parent.place = index
            }
        }
        if let page = document.page(at: place) { DispatchQueue.main.async { view.go(to: page) } }
        return view
    }

    private func update(_ view: PDFView, _ context: Context) {
        context.coordinator.parent = self
        if let page = document.page(at: place), view.currentPage !== page { view.go(to: page) }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> PDFView { make(context) }
    func updateNSView(_ view: PDFView, context: Context) { update(view, context) }
    #else
    func makeUIView(context: Context) -> PDFView { make(context) }
    func updateUIView(_ view: PDFView, context: Context) { update(view, context) }
    #endif

    final class Coordinator {
        var parent: PDFReader
        var observer: NSObjectProtocol?
        init(_ parent: PDFReader) { self.parent = parent }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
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
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .modifier(Zoomable(page: "\(place)", doubleTap: false, turn: turn))
            .onTapGesture { turn($0.x < geometry.size.width / 2 ? -1 : 1) }
            .clipped()
        }
        .padding(.bottom, 16)
        .task(id: place) { if files.indices.contains(place + 1) { _ = await ImageLoader.shared.image(files[place + 1]) } }
    }

    private func turn(_ by: Int) { if files.indices.contains(place + by) { place += by } }
}

/// Shows an EPUB chapter as a column of text in the app's colours.
private struct ChapterReader: PlatformViewRepresentable {
    let id: String
    let files: [URL]
    let root: URL
    @Binding var place: Int

    #if os(macOS)
    private static let margins = "40px 32px 140px", extra = ""
    #else
    /// Justified text leaves rivers of space in a column as narrow as a phone's.
    private static let margins = "24px 22px 120px", extra = "@media(max-width:600px){p{text-align:start!important}}"
    #endif

    func makeCoordinator() -> Coordinator { Coordinator() }
    private func make(_ context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let css = """
        html{background:#0d0e0f!important;overflow-x:hidden!important}body{box-sizing:border-box!important;overflow-x:clip!important;overflow-wrap:break-word;background:#0d0e0f!important;color:#eceae6!important;font:400 20px/1.65 ui-serif,Georgia,serif!important;max-width:38em;margin:0 auto!important;padding:\(Self.margins)!important}pre{white-space:pre-wrap!important}\(Self.extra)
        body *{color:inherit!important;background:transparent!important}p{font-size:inherit!important;line-height:inherit!important}a{color:#eceae6!important}img,svg,image{max-width:100%!important;height:auto!important}
        """.replacingOccurrences(of: "\n", with: "")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "var v=document.createElement('meta');v.name='viewport';v.content='width=device-width,initial-scale=1';(document.head||document.documentElement).appendChild(v);var s=document.createElement('style');s.textContent='\(css)';(document.head||document.documentElement).appendChild(s);", injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
        configuration.userContentController.addUserScript(WKUserScript(
            source: "addEventListener('scroll',function(){webkit.messageHandlers.scrolled.postMessage(scrollY/Math.max(1,document.documentElement.scrollHeight-innerHeight))},{passive:true})",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
        configuration.userContentController.add(context.coordinator, name: "scrolled")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.hideBackground()
        #if os(iOS)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swiped))
            swipe.direction = direction
            swipe.delegate = context.coordinator
            view.addGestureRecognizer(swipe)
        }
        #endif
        return view
    }

    private func update(_ view: WKWebView, _ context: Context) {
        context.coordinator.reader = self
        guard files.indices.contains(place), context.coordinator.shown != place else { return }
        context.coordinator.shown = place
        view.loadFileURL(files[place], allowingReadAccessTo: root)
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { make(context) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context) }
    static func dismantleNSView(_ view: WKWebView, coordinator _: Coordinator) { view.configuration.userContentController.removeScriptMessageHandler(forName: "scrolled") }
    #else
    func makeUIView(context: Context) -> WKWebView { make(context) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context) }
    static func dismantleUIView(_ view: WKWebView, coordinator _: Coordinator) { view.configuration.userContentController.removeScriptMessageHandler(forName: "scrolled") }
    #endif

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        /// How far down the chapter the reader is, kept so the book opens where it was left.
        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let reader, let shown, let depth = message.body as? Double else { return }
            UserDefaults.standard.set([Double(shown), depth], forKey: "book/\(reader.id)/depth")
        }

        func webView(_ view: WKWebView, didFinish _: WKNavigation!) {
            #if os(macOS)
            view.window?.makeFirstResponder(view)
            #endif
            guard let reader, let shown, let saved = UserDefaults.standard.array(forKey: "book/\(reader.id)/depth") as? [Double], saved.count == 2, Int(saved[0]) == shown, saved[1] > 0.001 else { return }
            view.evaluateJavaScript("scrollTo(0,\(saved[1])*(document.documentElement.scrollHeight-innerHeight))")
        }

        #if os(iOS)
        @objc func swiped(_ swipe: UISwipeGestureRecognizer) {
            guard let reader else { return }
            let next = reader.place + (swipe.direction == .left ? 1 : -1)
            if reader.files.indices.contains(next) { reader.place = next }
        }
        #endif

        var shown: Int?
        var reader: ChapterReader?
        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.isFileURL {
                // A link to another chapter turns to it, so the page count stays right.
                if action.navigationType == .linkActivated, let index = reader?.files.firstIndex(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }), index != shown { reader?.place = index; return .cancel }
                return .allow
            }
            if action.navigationType == .linkActivated { Platform.open(url) }
            return .cancel
        }
    }
}

#if os(iOS)
extension ChapterReader.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
}
#endif

// MARK: - Web trailers

struct TrailerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let url: URL

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            if let id = Self.youTubeID(url) { YouTubeView(id: id) }
            HStack(spacing: 8) {
                IconButton("chevron.left", "Back", size: 20) { withAnimation(.easeOut(duration: 0.2)) { model.trailer = nil } }
                Spacer()
                TextOption(title: "Open in browser", size: 17, dim: 0.85) { Platform.open(url); model.trailer = nil }.artShadow()
            }
            .barInsets(metrics, isFullScreen: model.isFullScreen)
        }
        .onAppear { if Self.youTubeID(url) == nil { Platform.open(url); model.trailer = nil } }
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

private extension WKWebView {
    /// Shows the app's own black until the page has something to draw.
    func hideBackground() {
        #if os(macOS)
        setValue(false, forKey: "drawsBackground")
        #else
        isOpaque = false
        backgroundColor = .clear
        #endif
    }
}

private struct YouTubeView: PlatformViewRepresentable {
    let id: String
    private func make() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.hideBackground()
        // YouTube only plays embeds that say which site they're on.
        view.loadHTMLString("""
        <!doctype html><meta name="referrer" content="strict-origin-when-cross-origin"><style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{border:0;width:100%;height:100%}</style>
        <iframe src="https://www.youtube-nocookie.com/embed/\(id)?autoplay=1&rel=0&modestbranding=1&playsinline=1" allow="autoplay; encrypted-media; fullscreen" allowfullscreen></iframe>
        """, baseURL: URL(string: "https://bloom.moulik.dev"))
        return view
    }

    #if os(macOS)
    func makeNSView(context _: Context) -> WKWebView { make() }
    func updateNSView(_: WKWebView, context _: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator _: ()) { view.loadHTMLString("", baseURL: nil) }
    #else
    func makeUIView(context _: Context) -> WKWebView { make() }
    func updateUIView(_: WKWebView, context _: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator _: ()) { view.loadHTMLString("", baseURL: nil) }
    #endif
}
