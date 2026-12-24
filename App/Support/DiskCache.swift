import CryptoKit
import Foundation

/// The last good reply for each screen, so screens open with content and refresh in place.
actor DiskCache {
    static let shared = DiskCache()

    nonisolated private let folder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = caches.appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Replies")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    nonisolated private func file(_ key: String) -> URL {
        folder.appending(path: SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    func read<T: Codable & Sendable>(_ key: String, as type: T.Type = T.self) -> T? { readNow(key) }

    /// Reads without a turn in the line, which is safe because files are only ever replaced whole.
    nonisolated func readNow<T: Codable>(_ key: String, as type: T.Type = T.self) -> T? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func write<T: Codable & Sendable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file(key), options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}
