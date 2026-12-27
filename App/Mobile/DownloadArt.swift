import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Gets a title's pictures ready for the Lock Screen and hands them to the extension.
enum DownloadArt {
    struct Names: Equatable, Sendable { var id: String, art: String?, logo: String? }

    /// Everything from one show or album has the same ones.
    static func id(of item: Item) -> String { item.seriesId ?? item.albumId ?? item.id }

    @MainActor static func prepare(_ item: Item, client: JellyfinClient, showsLogo: Bool) async -> Names {
        // The page has the same ones, so they're usually on this device already.
        let art = Artwork.behindAtFirst(item, client: client) ?? Artwork.poster(item, client: client, width: 960)
        let logo = showsLogo && ["Movie", "Episode"].contains(item.type) ? Artwork.logo(item, client: client) : nil
        return await Task.detached {
            @Sendable func get(_ url: URL?) async -> Data? { if let url { await ImageLoader.shared.data(url) } else { nil } }
            async let behind = get(art), name = get(logo)
            let id = id(of: item)
            return await Names(id: id, art: behind.flatMap(picture).flatMap { leave($0, id + ".art") }, logo: name.flatMap(Self.logo).flatMap { leave($0, id + ".logo") })
        }.value
    }

    // MARK: Drawing them

    /// The system refuses to show one that's bigger than its place, which on an iPad is 1000 pixels wide.
    static func picture(_ data: Data) -> Data? { ImageLoader.decode(data, maxPixels: 960).flatMap { encoded($0, .jpeg, quality: 0.7) } }

    /// Many have wide empty edges, which would leave them out of line with everything below.
    static func logo(_ data: Data) -> Data? { ImageLoader.decode(data, maxPixels: 600).flatMap(trimmed).flatMap { encoded($0, .png) } }

    static func trimmed(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let isDrawn = alpha.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return image }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0 ..< height {
            for x in 0 ..< width where alpha[y * width + x] > 12 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = y
            }
        }
        guard right >= left else { return nil }
        return image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1))
    }

    private static func encoded(_ image: CGImage, _ type: UTType, quality: Double = 1) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    // MARK: Handing them over

    /// The phone is locked when they're looked at most.
    private static let access = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    /// The extension's part of the keychain. It's called after whoever signed the app, just like the app's own, where things go that aren't meant for any other.
    private static let group: String? = {
        guard let app = Bundle.main.bundleIdentifier, let place = Bundle.main.builtInPlugInsURL?.appending(path: "BloomActivity.appex"), let activity = Bundle(url: place)?.bundleIdentifier else { return nil }
        let query = DownloadPictures.query("group").merging([kSecReturnAttributes as String: true]) { $1 }
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) != errSecSuccess { SecItemAdd(query.merging([kSecValueData as String: Data(), kSecAttrAccessible as String: access]) { $1 } as CFDictionary, &result) }
        guard let own = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String, own.hasSuffix(app) else { return nil }
        return own.dropLast(app.count) + activity
    }()

    /// Its name, once it's there.
    static func leave(_ data: Data, _ name: String) -> String? {
        guard let group else { return nil }
        let query = DownloadPictures.query(name).merging([kSecAttrAccessGroup as String: group]) { $1 }
        let new: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: access]
        var status = SecItemUpdate(query as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(new) { $1 } as CFDictionary, nil) }
        return status == errSecSuccess ? name : nil
    }

    /// Takes away the ones nothing shows anymore.
    static func keep(only names: Set<String>) {
        guard let group else { return }
        let all = DownloadPictures.query().merging([kSecAttrAccessGroup as String: group]) { $1 }
        var result: CFTypeRef?
        SecItemCopyMatching(all.merging([kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]) { $1 } as CFDictionary, &result)
        for name in (result as? [[String: Any]] ?? []).compactMap({ $0[kSecAttrAccount as String] as? String }) where !names.contains(name) {
            SecItemDelete(all.merging([kSecAttrAccount as String: name]) { $1 } as CFDictionary)
        }
    }
}
