import CoreGraphics
import Foundation

/// The small frames shown while scrubbing, from the server's trickplay tiles, the Jellyscrub plugin, or chapter images.
@MainActor
final class PreviewImages {
    private enum Kind {
        case tiles(Trickplay, source: String)
        case frames([Data], interval: Double)
        case chapters([Chapter])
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

    static func make(client: JellyfinClient, item: Item, source: MediaSource) async -> PreviewImages? {
        let sourceID = source.id ?? item.id
        if let widths = item.trickplay?[sourceID] ?? item.trickplay?.first?.value,
           let best = widths.values.sorted(by: { $0.width < $1.width }).first(where: { $0.width >= 320 }) ?? widths.values.max(by: { $0.width < $1.width }) {
            return PreviewImages(client: client, itemID: item.id, aspect: CGFloat(best.width) / CGFloat(max(1, best.height)), kind: .tiles(best, source: sourceID))
        }
        let aspect = CGFloat(source.video?.width ?? 16) / CGFloat(max(1, source.video?.height ?? 9))
        if !client.isModern, let (frames, interval) = await scrubFrames(client: client, itemID: item.id) {
            return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .frames(frames, interval: interval))
        }
        if let chapters = item.chapters, chapters.contains(where: { $0.imageTag != nil }) {
            return PreviewImages(client: client, itemID: item.id, aspect: aspect, kind: .chapters(chapters))
        }
        return nil
    }

    func image(at time: Double) async -> CGImage? {
        switch kind {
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
        guard let image = await ImageLoader.shared.image(url, headers: ["Authorization": client.authorization]) else { return nil }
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
