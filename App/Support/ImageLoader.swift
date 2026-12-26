import ImageIO
import SwiftUI

/// Loads, downsamples and caches artwork off the main thread, what's on the screen before what might be next.
actor ImageLoader {
    static let shared = ImageLoader()

    /// How soon a picture is needed.
    enum Urgency: Int, Comparable, Sendable {
        /// Nice to have, and big.
        case last
        /// Further along than what's on the screen.
        case later
        /// Belongs to the page behind something that's on the screen.
        case soon
        /// Belongs to the page behind what's being pointed at.
        case next
        /// On the screen.
        case now
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// Decoded images, readable without suspending so that cached artwork appears on the first frame.
    nonisolated(unsafe) private static let memory = cache(megabytes: Platform.isMac ? 120 : 60)
    /// The ones that fill a window. A single one takes as much as twenty posters, and would push those out.
    nonisolated(unsafe) private static let large = cache(megabytes: Platform.isMac ? 70 : 40)
    private static let largeCost = 8 << 20
    /// The longest side of the biggest screen. A picture with more in it only takes more memory.
    nonisolated(unsafe) static var screen = 3840

    private static func cache(megabytes: Int) -> NSCache<NSURL, CGImage> {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = megabytes << 20
        return cache
    }

    private struct Job {
        var urgency: Urgency
        let order: Int
        var headers: [String: String] = [:]
        /// A sheet of small pictures, which has to keep its size.
        var isSheet = false
        var waiting: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
        /// Fetched ahead of time. Only the disk keeps it until someone asks for the picture itself.
        var isAhead = false
        var isRunning = false
    }

    private let session: URLSession
    private var jobs: [URL: Job] = [:]
    private var orders = 0
    private var running = 0
    private var fetched = Set<URL>()
    /// Set while a video plays, which needs the connection for itself.
    private var isResting = false

    init(configuration: URLSessionConfiguration? = nil) {
        if let configuration { session = URLSession(configuration: configuration); return }
        let configuration = URLSessionConfiguration.default
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Artwork")
        // Every artwork URL carries the image's tag, so a cached copy never goes stale.
        configuration.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 2 << 30, directory: folder)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 10
        session = URLSession(configuration: configuration)
    }

    nonisolated static func cached(_ url: URL) -> CGImage? { memory.object(forKey: url as NSURL) ?? large.object(forKey: url as NSURL) }

    private nonisolated static func keep(_ image: CGImage, _ url: URL) {
        let cost = image.bytesPerRow * image.height
        (cost > largeCost ? large : memory).setObject(image, forKey: url as NSURL, cost: cost)
    }

    /// The picture, decoded. Giving up on it before its turn takes it out of the line.
    func image(_ url: URL, _ urgency: Urgency = .now, headers: [String: String] = [:], isSheet: Bool = false) async -> CGImage? {
        if let image = Self.cached(url) { return image }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                var job = jobs[url] ?? newJob(urgency)
                job.waiting[id] = continuation
                job.urgency = max(job.urgency, urgency)
                if !job.isRunning { job.headers = headers }
                if isSheet { job.isSheet = true }
                jobs[url] = job
                start()
            }
        } onCancel: { Task { await self.giveUp(url, id) } }
    }

    /// Decodes a picture that's on this device already, on the thread that asks.
    nonisolated static func warm(_ url: URL) {
        guard cached(url) == nil, let data = shared.session.configuration.urlCache?.cachedResponse(for: URLRequest(url: url))?.data, let image = decode(data, maxPixels: screen) else { return }
        keep(image, url)
    }

    /// Brings pictures onto this device without decoding them, in the order given.
    func fetch(_ urls: [URL], _ urgency: Urgency) {
        for url in urls where !fetched.contains(url) && Self.cached(url) == nil {
            var job = jobs[url] ?? newJob(urgency)
            job.isAhead = true
            job.urgency = max(job.urgency, urgency)
            jobs[url] = job
        }
        start()
    }

    func rest(_ on: Bool) {
        isResting = on
        start()
    }

    private func newJob(_ urgency: Urgency) -> Job {
        orders += 1
        return Job(urgency: urgency, order: orders)
    }

    private func giveUp(_ url: URL, _ id: UUID) {
        guard var job = jobs[url], let continuation = job.waiting.removeValue(forKey: id) else { return }
        continuation.resume(returning: nil)
        if job.waiting.isEmpty, !job.isRunning, !job.isAhead { jobs[url] = nil } else {
            if job.waiting.isEmpty { job.urgency = min(job.urgency, .soon) }
            jobs[url] = job
        }
    }

    /// What's on the screen may use every connection. Everything else goes a few at a time, and only once nothing on the screen is waiting.
    private func start() {
        while let (url, job) = jobs.filter({ !$0.value.isRunning }).min(by: { ($1.value.urgency, $0.value.order) < ($0.value.urgency, $1.value.order) }) {
            guard running < (job.urgency == .now ? 12 : job.urgency == .next ? 6 : 3), job.urgency >= .next || !isResting else { return }
            jobs[url]?.isRunning = true
            running += 1
            let headers = job.headers, session = session
            Task.detached(priority: job.urgency >= .next ? .userInitiated : .utility) {
                let data = await Self.data(url, headers: headers, session: session)
                await self.arrived(url, data)
            }
        }
    }

    private func arrived(_ url: URL, _ data: Data?) async {
        if data != nil { fetched.insert(url) }
        guard let data, let job = jobs[url], !job.waiting.isEmpty else { return finish(url, nil) }
        finish(url, await Task.detached(priority: .userInitiated) { Self.decode(data, maxPixels: job.isSheet ? nil : Self.screen) }.value)
    }

    private func finish(_ url: URL, _ image: CGImage?) {
        running -= 1
        if let image { Self.keep(image, url) }
        guard let job = jobs.removeValue(forKey: url) else { return start() }
        for continuation in job.waiting.values { continuation.resume(returning: image) }
        start()
    }

    /// The file itself, straight away and without a place in the line.
    func data(_ url: URL, headers: [String: String] = [:]) async -> Data? { await Self.data(url, headers: headers, session: session) }

    nonisolated private static func data(_ url: URL, headers: [String: String], session: URLSession) async -> Data? {
        if !MissingArtwork.isMissing(url) {
            var request = URLRequest(url: url)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            guard let (data, response) = try? await session.data(for: request) else { return nil }
            guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return data }
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let width = query?.first { ["maxWidth", "fillWidth"].contains($0.name) }?.value.flatMap(Int.init)
        for wanted in MissingArtwork.wanted(url) {
            guard let found = await MissingArtwork.shared.url(wanted, width: width), let (data, response) = try? await session.data(from: found),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            return data
        }
        return nil
    }

    nonisolated static func decode(_ data: Data, maxPixels: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if let maxPixels {
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixels
        } else {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 4096
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 4096
            options[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func clear() {
        forget()
        Task { await shared.clearDisk() }
    }

    /// Lets go of the decoded copies when memory runs short.
    nonisolated static func forget() {
        memory.removeAllObjects()
        large.removeAllObjects()
    }

    /// Whether a picture is on this device, as far as that's known without looking for it on the disk.
    func has(_ url: URL) -> Bool { Self.cached(url) != nil || fetched.contains(url) }

    private func clearDisk() {
        fetched = []
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

/// Decodes the small blurred previews that Jellyfin stores with each image.
enum BlurHash {
    private static let digits: [Character: Int] = Dictionary(uniqueKeysWithValues:
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~".enumerated().map { ($1, $0) })
    nonisolated(unsafe) private static let cache = NSCache<NSString, CGImage>()

    private static func value(_ text: Substring) -> Int? {
        text.reduce(0 as Int?) { total, character in
            guard let total, let digit = digits[character] else { return nil }
            return total * 83 + digit
        }
    }

    static func image(_ hash: String, width: Int = 24, height: Int = 24) -> CGImage? {
        if let image = cache.object(forKey: hash as NSString) { return image }
        guard hash.count >= 6, let size = value(hash.prefix(1)) else { return nil }
        let columns = size % 9 + 1, rows = size / 9 + 1
        guard hash.count == 4 + 2 * columns * rows, let maximum = value(hash.dropFirst().prefix(1)), let average = value(hash.dropFirst(2).prefix(4)) else { return nil }
        let scale = Float(maximum + 1) / 166

        func linear(_ value: Int) -> Float {
            let v = Float(value) / 255
            return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
        }
        func signed(_ value: Int) -> Float {
            let v = (Float(value) - 9) / 9
            return copysignf(v * v, v) * scale
        }

        var colors: [SIMD3<Float>] = [SIMD3(linear(average >> 16), linear(average >> 8 & 255), linear(average & 255))]
        for index in 1 ..< max(1, columns * rows) {
            guard let v = value(hash.dropFirst(4 + index * 2).prefix(2)) else { return nil }
            colors.append(SIMD3(signed(v / 361), signed(v / 19 % 19), signed(v % 19)))
        }

        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                var color = SIMD3<Float>()
                for row in 0 ..< rows {
                    for column in 0 ..< columns {
                        let basis = cosf(.pi * Float(x) * Float(column) / Float(width)) * cosf(.pi * Float(y) * Float(row) / Float(height))
                        color += colors[row * columns + column] * basis
                    }
                }
                for channel in 0 ..< 3 {
                    let v = min(1, max(0, color[channel]))
                    let encoded = v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
                    pixels[(y * width + x) * 4 + channel] = UInt8(encoded * 255 + 0.5)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        cache.setObject(image, forKey: hash as NSString)
        return image
    }
}
