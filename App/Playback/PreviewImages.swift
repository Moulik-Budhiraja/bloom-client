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
        let isNear: Bool
    }

    private enum Kind {
        case tiles(Trickplay, source: String)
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
            return PreviewImages(client: client, itemID: item.id, aspect: CGFloat(best.width) / CGFloat(max(1, best.height)), kind: .tiles(best, source: sourceID))
        }
        let aspect = CGFloat(source.video?.width ?? 16) / CGFloat(max(1, source.video?.height ?? 9))
        if !client.isModern, let (frames, interval) = await scrubFrames(client: client, itemID: item.id) {
            return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .frames(frames, interval: interval))
        }
        // Dolby Vision's own colours can't be turned into a small picture this way.
        if let file, file.duration > 30, source.video != nil, source.video?.dvProfile != 5 {
            let shelf = FrameShelf(file: file)
            // Opening the file again while it has just started playing is a lot to ask of a phone, so that waits until a picture is wanted.
            if !Platform.isMac { return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .grabbed(shelf)) }
            if let aspect = await shelf.open() { return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .grabbed(shelf)) }
        }
        if let chapters = item.chapters, chapters.contains(where: { $0.imageTag != nil }) {
            return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .chapters(chapters))
        }
        return nil
    }

    /// The closest picture that's here already, to show until the right one is.
    func nearest(to time: Double) -> CGImage? { if case let .grabbed(shelf) = kind { shelf.nearest(to: time) } else { nil } }

    /// Gets pictures ready before anyone asks for them, for as long as there's room for it.
    func fill(while hasRoom: @escaping @MainActor () -> Bool) { if case let .grabbed(shelf) = kind { shelf.fill(while: hasRoom) } }

    /// What a chapter looks like.
    func image(ofChapterAt start: Double) async -> CGImage? {
        // A picture from the file can be from some seconds before the place that was asked for.
        if case .grabbed = kind { await image(at: start + 8) } else { await image(at: start + 1) }
    }

    func image(at time: Double) async -> CGImage? {
        switch kind {
        case let .grabbed(shelf): return await shelf.image(at: time)
        case let .tiles(info, source):
            let frame = min(max(0, Int(time * 1000) / max(1, info.interval)), max(0, info.thumbnailCount - 1))
            let perTile = max(1, info.tileWidth * info.tileHeight)
            let tile = frame / perTile, place = frame % perTile
            guard let sheet = await load(tile, client.url("/Videos/\(itemID)/Trickplay/\(info.width)/\(tile).jpg", ["mediaSourceId": source])) else { return nil }
            let width = sheet.width / info.tileWidth, height = info.height * sheet.width / (info.width * info.tileWidth)
            return sheet.cropping(to: CGRect(x: place % info.tileWidth * width, y: place / info.tileWidth * height, width: width, height: height))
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

/// Pictures taken out of a video, kept as small files so that hundreds of them take up a few megabytes.
@MainActor
final class FrameShelf {
    private let grabber: MPVFrameGrabber
    private let duration: Double
    private let isNear: Bool
    /// How many seconds one picture stands for.
    private let step: Double
    private var frames: [Int: Data] = [:]
    private let decoded = NSCache<NSNumber, CGImage>()
    private var isBusy = false
    private var hasRoom: @MainActor () -> Bool = { false }
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var fillTask: Task<Void, Never>?
    private var restTask: Task<Void, Never>?

    init(file: PreviewImages.File) {
        grabber = MPVFrameGrabber(url: file.url, headers: file.headers)
        duration = file.duration
        isNear = file.isNear
        step = max(2, duration / 720)
        decoded.countLimit = 24
    }

    deinit {
        fillTask?.cancel()
        restTask?.cancel()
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

    /// Takes pictures all along the video, far apart at first and then in between, so that there's always one close by.
    func fill(while hasRoom: @escaping @MainActor () -> Bool) {
        self.hasRoom = hasRoom
        guard isNear, fillTask == nil else { return }
        fillTask = Task { [weak self] in
            for share in Self.spread(48) {
                // A phone goes on with it at the next pause, a Mac as soon as enough is buffered again.
                while let self, !Task.isCancelled, !self.hasRoom() { try? await Task.sleep(for: .seconds(1)) }
                guard !Task.isCancelled, let self else { return }
                if waiting.isEmpty, !isBusy { _ = await image(at: share * duration) }
                try? await Task.sleep(for: .milliseconds(120))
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
