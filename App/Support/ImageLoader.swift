import AppKit
import ImageIO
import SwiftUI

/// Loads, downsamples and caches artwork off the main thread.
actor ImageLoader {
    static let shared = ImageLoader()

    /// Decoded images, readable without suspending so that cached artwork appears on the first frame.
    nonisolated(unsafe) private static let memory: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = 400 << 20
        return cache
    }()

    private let session: URLSession
    private var running: [URL: Task<CGImage?, Never>] = [:]

    init() {
        let configuration = URLSessionConfiguration.default
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Artwork")
        // Every artwork URL carries the image's tag, so a cached copy never goes stale.
        configuration.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 2 << 30, directory: folder)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 10
        session = URLSession(configuration: configuration)
    }

    nonisolated static func cached(_ url: URL) -> CGImage? { memory.object(forKey: url as NSURL) }

    func image(_ url: URL, maxPixels: Int? = nil, headers: [String: String] = [:]) async -> CGImage? {
        if let image = Self.cached(url) { return image }
        if let task = running[url] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { [session] () -> CGImage? in
            await Self.data(url, headers: headers, session: session).flatMap { Self.decode($0, maxPixels: maxPixels) }
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image { Self.memory.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height) }
        return image
    }

    func data(_ url: URL) async -> Data? { await Self.data(url, headers: [:], session: session) }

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
        memory.removeAllObjects()
        Task { shared.session.configuration.urlCache?.removeAllCachedResponses() }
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
