import CoreGraphics
import Foundation
import ImageIO
import MPVUI

/// The small frames shown while scrubbing: the server's trickplay tiles or those of the Jellyscrub plugin, and frames taken out of the file for servers that have neither.
@MainActor
final class PreviewImages {
    /// The file itself, for taking pictures out of it.
    struct File { let url: URL; let headers: String?; let duration: Double
        /// Whether pictures can be taken ahead of time without slowing anything down.
        let mayFetch: Bool
        /// Where the player reads it, so that nothing is fetched twice.
        var source: MPVMediaSource?
    }

    private enum Kind {
        case tiles(TileShelf)
        case frames([Data], interval: Double)
        case chapters([Chapter])
        case grabbed(FrameShelf)
    }

    let aspect: CGFloat
    private let client: JellyfinClient
    private let itemID: String
    private let kind: Kind
    private let cache = NSCache<NSNumber, CGImage>()

    private init(client: JellyfinClient, itemID: String, aspect: CGFloat, kind: Kind) {
        self.client = client
        self.itemID = itemID
        self.aspect = aspect
        self.kind = kind
        cache.countLimit = 24
    }

    static func make(client: JellyfinClient, item: Item, source: MediaSource, file: File? = nil) async -> PreviewImages? {
        let sourceID = source.id ?? item.id
        if let widths = item.trickplay?[sourceID] ?? item.trickplay?.first?.value,
           let best = widths.values.sorted(by: { $0.width < $1.width }).first(where: { $0.width >= 320 }) ?? widths.values.max(by: { $0.width < $1.width }) {
            let shelf = TileShelf(best) { [id = item.id] sheet in
                let url = client.url("/Videos/\(id)/Trickplay/\(best.width)/\(sheet).jpg", ["mediaSourceId": sourceID])
                return await ImageLoader.shared.data(url, headers: ["Authorization": client.authorization])
            }
            return PreviewImages(client: client, itemID: item.id, aspect: CGFloat(best.width) / CGFloat(max(1, best.height)), kind: .tiles(shelf))
        }
        let aspect = CGFloat(source.video?.width ?? 16) / CGFloat(max(1, source.video?.height ?? 9))
        if !client.isModern, let (frames, interval) = await scrubFrames(client: client, itemID: item.id) {
            return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .frames(frames, interval: interval))
        }
        // Dolby Vision's own colours can't be turned into a small picture this way.
        if let file, file.duration > 30, source.video != nil, source.video?.dvProfile != 5 {
            let shelf = FrameShelf(file: file)
            // Opening the file again while it has just started playing is a lot to ask of a phone, so that waits until enough is buffered.
            if !Platform.isMac { return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .grabbed(shelf)) }
            if let aspect = await shelf.open() { return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .grabbed(shelf)) }
        }
        if let chapters = item.chapters, chapters.contains(where: { $0.imageTag != nil }) {
            return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .chapters(chapters))
        }
        return nil
    }

    /// The closest picture that's here already, to show until the right one is.
    func nearest(to time: Double) -> CGImage? {
        switch kind {
        case let .grabbed(shelf): shelf.nearest(to: time)
        case let .tiles(shelf): shelf.nearest(to: time)
        default: nil
        }
    }

    /// Whether the pictures are taken out of the file here, which is a lot more work than fetching the server's.
    var areGrabbed: Bool { if case .grabbed = kind { true } else { false } }

    /// Gets pictures ready before anyone asks for them, whenever there's room for it.
    func fill(around place: @escaping @MainActor () -> Double, while hasRoom: @escaping @MainActor () -> Bool) {
        switch kind {
        case let .grabbed(shelf): shelf.fill(while: hasRoom)
        case let .tiles(shelf): shelf.fill(around: place, while: hasRoom)
        default: break
        }
    }

    /// Somebody will probably look here in a moment. A nil time drops a guess that's still waiting.
    func expect(_ time: Double?) {
        switch kind {
        case let .grabbed(shelf): shelf.expect(time)
        case let .tiles(shelf): shelf.expect(time)
        default: break
        }
    }

    /// What a chapter looks like.
    func image(ofChapterAt start: Double) async -> CGImage? {
        // A picture from the file can be from some seconds before the place that was asked for.
        if case .grabbed = kind { await image(at: start + 8) } else { await image(at: start + 1) }
    }

    func image(at time: Double) async -> CGImage? {
        switch kind {
        case let .grabbed(shelf): return await shelf.image(at: time)
        case let .tiles(shelf): return await shelf.image(at: time)
        case let .frames(frames, interval):
            guard !frames.isEmpty else { return nil }
            let frame = min(max(0, Int(time / interval)), frames.count - 1)
            if let image = cache.object(forKey: frame as NSNumber) { return image }
            guard let image = ImageLoader.decode(frames[frame], maxPixels: nil) else { return nil }
            cache.setObject(image, forKey: frame as NSNumber)
            return image
        case let .chapters(chapters):
            guard let index = chapters.lastIndex(where: { $0.start <= time }), let tag = chapters[index].imageTag else { return nil }
            return await load(index, client.url("/Items/\(itemID)/Images/Chapter/\(index)", ["tag": tag, "maxWidth": "480", "quality": "90"]))
        }
    }

    private func load(_ key: Int, _ url: URL) async -> CGImage? {
        if let image = cache.object(forKey: key as NSNumber) { return image }
        guard let image = await ImageLoader.shared.image(url, headers: ["Authorization": client.authorization], isSheet: true) else { return nil }
        cache.setObject(image, forKey: key as NSNumber)
        return image
    }

    /// Reads the BIF file made by the Jellyscrub plugin, which servers before 10.9 use for previews.
    private static func scrubFrames(client: JellyfinClient, itemID: String) async -> ([Data], Double)? {
        struct Manifest: Decodable { var widthResolutions: [Int]? }
        guard let manifest: Manifest = try? await client.get("/Trickplay/\(itemID)/GetManifest"),
              let width = manifest.widthResolutions?.sorted().first(where: { $0 >= 320 }) ?? manifest.widthResolutions?.max(),
              let data = try? await client.data("GET", "/Trickplay/\(itemID)/\(width)/GetBIF") else { return nil }
        return await Task.detached { parseBIF(data) }.value
    }

    nonisolated static func parseBIF(_ data: Data) -> ([Data], Double)? {
        guard data.count > 72, data.prefix(4) == Data([0x89, 0x42, 0x49, 0x46]) else { return nil }
        func word(_ offset: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << ($1 * 8) } }
        let count = word(12), interval = max(1, word(16))
        guard count > 0, data.count >= 64 + (count + 1) * 8 else { return nil }
        let frames = (0 ..< count).compactMap { index -> Data? in
            let start = word(64 + index * 8 + 4), end = word(64 + index * 8 + 12)
            guard start < end, end <= data.count else { return nil }
            return data.subdata(in: data.startIndex + start ..< data.startIndex + end)
        }
        return (frames, Double(interval) / 1000)
    }
}

/// The server's own previews: sheets of a hundred small pictures, a megabyte each. All of them are fetched once a film has a head start,
/// because a finger goes through a whole film in a second. A tiny version of each stays decoded, which shows at once while the sheet itself is.
@MainActor
final class TileShelf {
    private let info: Trickplay
    private let fetch: @Sendable (Int) async -> Data?
    private let count: Int
    private var packed: [Int: Data] = [:]
    private var small: [Int: CGImage] = [:]
    /// Whole sheets take 17 MB each.
    private let whole = NSCache<NSNumber, CGImage>()
    private var arriving: [Int: Task<Void, Never>] = [:]
    private var decoding: [Int: Task<CGImage?, Never>] = [:]
    private var prediction: Task<Void, Never>?
    private var failed: [Int: Date] = [:]
    /// The sheet somebody looked at last.
    private var asked: (sheet: Int, at: Date)?
    private var fillTask: Task<Void, Never>?

    init(_ info: Trickplay, fetch: @escaping @Sendable (Int) async -> Data?) {
        self.info = info
        self.fetch = fetch
        let perSheet = max(1, info.tileWidth * info.tileHeight)
        count = (max(1, info.thumbnailCount) + perSheet - 1) / perSheet
        whole.countLimit = 3
    }

    deinit {
        fillTask?.cancel()
        prediction?.cancel()
        for task in arriving.values { task.cancel() }
    }

    private func spot(_ time: Double) -> (sheet: Int, place: Int) {
        let frame = min(max(0, Int(time * 1000) / max(1, info.interval)), max(0, info.thumbnailCount - 1)), perSheet = max(1, info.tileWidth * info.tileHeight)
        return (frame / perSheet, frame % perSheet)
    }

    private func cut(_ sheet: CGImage, _ place: Int) -> CGImage? {
        let across = max(1, info.tileWidth), width = Double(sheet.width) / Double(across), height = Double(info.height) * width / Double(max(1, info.width))
        let x = Double(place % across) * width, y = Double(place / across) * height
        return sheet.cropping(to: CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.down), height: height.rounded(.down)))
    }

    /// What's here already, small if need be.
    func nearest(to time: Double) -> CGImage? {
        let (sheet, place) = spot(time)
        return (whole.object(forKey: sheet as NSNumber) ?? small[sheet]).flatMap { cut($0, place) }
    }

    func image(at time: Double) async -> CGImage? {
        let (sheet, place) = spot(time)
        if let known = whole.object(forKey: sheet as NSNumber) { return cut(known, place) }
        await have(sheet)
        guard !Task.isCancelled, let data = packed[sheet] else { return nil }
        let task = decoding[sheet] ?? Task { await Task.detached(priority: .userInitiated) { ImageLoader.decode(data, maxPixels: nil) }.value }
        decoding[sheet] = task
        let image = await task.value
        decoding[sheet] = nil
        guard let image else { return nil }
        whole.setObject(image, forKey: sheet as NSNumber)
        return cut(image, place)
    }

    /// Decodes a sheet before it's needed.
    func expect(_ time: Double?) {
        prediction?.cancel()
        guard let time, whole.object(forKey: spot(time).sheet as NSNumber) == nil, decoding.isEmpty else { return }
        prediction = Task { [weak self] in
            guard !Task.isCancelled else { return }
            _ = await self?.image(at: time)
        }
    }

    /// Fetches every sheet, the closest to a place first.
    /// Each waits until there's room, because the film comes over the same line. That can take minutes, so the place is looked up every time.
    func fill(around place: @escaping @MainActor () -> Double, while hasRoom: @escaping @MainActor () -> Bool) {
        guard fillTask == nil else { return }
        fillTask = Task { [weak self, count] in
            var left = Array(0 ..< count)
            while !left.isEmpty {
                while !Task.isCancelled, !hasRoom() { try? await Task.sleep(for: .seconds(1)) }
                guard !Task.isCancelled, let here = self?.spot(place()).sheet, let next = left.min(by: { abs($0 - here) < abs($1 - here) }) else { return }
                left.removeAll { $0 == next }
                guard let work = self?.arrival(of: next) else { continue }
                await work.value
            }
        }
    }

    /// A hand passes many sheets within a second. They come one after the other, and those it has left by then not at all, so that the one it
    /// stays at has the line to itself. One that hangs holds up the others for three seconds at most.
    private func have(_ sheet: Int) async {
        while packed[sheet] == nil, arriving[sheet] == nil, let asked, arriving[asked.sheet] != nil, asked.at.timeIntervalSinceNow > -3 {
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return }
        }
        guard let work = arrival(of: sheet) else { return }
        asked = (sheet, .now)
        await work.value
    }

    /// Nothing when it's here, or when it couldn't be had a moment ago.
    private func arrival(of sheet: Int) -> Task<Void, Never>? {
        guard packed[sheet] == nil else { return nil }
        if let known = arriving[sheet] { return known }
        if let date = failed[sheet], Date().timeIntervalSince(date) < 3 { return nil }
        let task = Task { [weak self, fetch] in
            let data = await fetch(sheet)
            let tiny = await Task.detached(priority: .userInitiated) { data.flatMap(Self.shrink) }.value
            guard let self else { return }
            arriving[sheet] = nil
            guard let data, let tiny else { return failed[sheet] = .now }
            packed[sheet] = data
            small[sheet] = tiny
        }
        arriving[sheet] = task
        return task
    }

    /// A quarter of the size, which JPEG can be read at without decoding all of it.
    nonisolated private static func shrink(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let longest = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        return longest > 0 ? ImageLoader.decode(data, maxPixels: max(1, longest / 4)) : nil
    }
}

/// Pictures taken out of a video, kept as small files so that hundreds of them take up a few megabytes.
@MainActor
final class FrameShelf {
    private let grabber: MPVFrameGrabber
    private let duration: Double
    private let mayFetch: Bool
    /// How many seconds one picture stands for.
    private let step: Double
    private var frames: [Int: Data] = [:]
    private let decoded = NSCache<NSNumber, CGImage>()
    private var isBusy = false
    private var hasRoom: @MainActor () -> Bool = { false }
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var fillTask: Task<Void, Never>?
    private var restTask: Task<Void, Never>?
    private var prediction: Task<Void, Never>?

    init(file: PreviewImages.File) {
        grabber = MPVFrameGrabber(source: file.source ?? .init(url: file.url), headers: file.headers)
        duration = file.duration
        mayFetch = file.mayFetch
        step = max(2, duration / 720)
        decoded.countLimit = 24
    }

    deinit {
        fillTask?.cancel()
        restTask?.cancel()
        prediction?.cancel()
        grabber.stop()
    }

    /// The shape of the picture, or nil when the file can't be read.
    func open() async -> CGFloat? {
        await turn()
        defer { done() }
        return await grabber.open()
    }

    func nearest(to time: Double) -> CGImage? {
        let slot = slot(time)
        guard let best = frames.keys.min(by: { abs($0 - slot) < abs($1 - slot) }), Double(abs(best - slot)) * step < duration / 20 else { return nil }
        return picture(best)
    }

    func image(at time: Double) async -> CGImage? {
        let slot = slot(time)
        if let known = picture(slot) { return known }
        await turn()
        defer { done() }
        // Whoever asked may have moved on in the meantime, or someone else may have asked for the same.
        if let known = picture(slot) { return known }
        guard !Task.isCancelled else { return nil }
        return await take(slot)
    }

    /// Takes a picture before anyone waits for it, as long as nobody waits for another one.
    func expect(_ time: Double?) {
        prediction?.cancel()
        guard let time, !isBusy, frames[slot(time)] == nil else { return }
        prediction = Task { [weak self] in
            guard !Task.isCancelled else { return }
            _ = await self?.image(at: time)
        }
    }

    /// Takes pictures all along the video, far apart at first and then in between, so that there's always one close by.
    func fill(while hasRoom: @escaping @MainActor () -> Bool) {
        self.hasRoom = hasRoom
        guard mayFetch, fillTask == nil else { return }
        fillTask = Task { [weak self] in
            for share in Self.spread(48) {
                while let self, !Task.isCancelled, !self.hasRoom() { try? await Task.sleep(for: .seconds(1)) }
                guard !Task.isCancelled, let self else { return }
                if waiting.isEmpty, !isBusy { _ = await image(at: share * duration) }
                // A phone's own video goes first, so there the pictures come one by one.
                try? await Task.sleep(for: .milliseconds(Platform.isMac ? 120 : 700))
            }
        }
    }

    /// Places from 0 to 1, each in the largest gap that the ones before it have left.
    nonisolated static func spread(_ count: Int) -> [Double] {
        (1 ... count).map { index in
            var share = 0.0, part = 0.5, rest = index
            while rest > 0 { if rest & 1 == 1 { share += part }; part /= 2; rest >>= 1 }
            return share
        }
    }

    private func slot(_ time: Double) -> Int { Int(min(max(0, time), max(0, duration - 2)) / step) }

    private func picture(_ slot: Int) -> CGImage? {
        if let image = decoded.object(forKey: slot as NSNumber) { return image }
        guard let data = frames[slot], let image = ImageLoader.decode(data, maxPixels: nil) else { return nil }
        decoded.setObject(image, forKey: slot as NSNumber)
        return image
    }

    private func take(_ slot: Int) async -> CGImage? {
        guard let image = await grabber.frame(at: (Double(slot) + 0.5) * step) else { return nil }
        decoded.setObject(image, forKey: slot as NSNumber)
        frames[slot] = await Task.detached(priority: .utility) { Self.pack(image) }.value
        return image
    }

    nonisolated private static func pack(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // One at a time. The decoder is let go when nobody has asked for a while.
    private func turn() async {
        restTask?.cancel()
        if !isBusy { isBusy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func done() {
        if !waiting.isEmpty { return waiting.removeFirst().resume() }
        isBusy = false
        restTask?.cancel()
        restTask = Task { [grabber] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { grabber.rest() }
        }
    }
}
