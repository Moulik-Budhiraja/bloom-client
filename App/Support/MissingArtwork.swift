import Foundation
import os

/// Finds pictures for titles the server has none for, by asking the server to search the sources it's set up with.
/// Nothing on the server changes.
actor MissingArtwork {
    static let shared = MissingArtwork()

    struct Wanted: Equatable, Sendable { let id: String, kind: String }

    /// Set without waiting, so that the first screen's pictures already know which server to ask.
    private static let current = OSAllocatedUnfairLock<JellyfinClient?>(initialState: nil)
    private var client: JellyfinClient?
    /// What each item turned out to have, as kinds of picture and their addresses.
    private var found: [String: [String: URL]] = [:]
    private var running: [String: Task<[String: URL]?, any Error>] = [:]

    nonisolated static func use(_ client: JellyfinClient?) { current.withLock { $0 = client } }

    /// The pictures a URL asks for, best first. A URL the server was meant to answer is asking for the picture it names.
    nonisolated static func wanted(_ url: URL) -> [Wanted] {
        let named = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "missing" }?.value
        let parts = url.pathComponents
        if let named {
            return named.split(separator: ",").compactMap { entry -> Wanted? in
                let words = entry.split(separator: "/")
                return words.count == 2 ? Wanted(id: String(words[0]), kind: String(words[1])) : nil
            }
        }
        guard let items = parts.lastIndex(of: "Items"), parts.count > items + 3, parts[items + 2] == "Images" else { return [] }
        guard parts.count == items + 4 || parts.last == "0", ["Primary", "Backdrop", "Logo"].contains(parts[items + 3]) else { return [] }
        return [Wanted(id: parts[items + 1], kind: parts[items + 3])]
    }

    nonisolated static func isMissing(_ url: URL) -> Bool { url.query()?.contains("missing=") == true }

    /// Throws when the server couldn't be asked.
    func url(_ wanted: Wanted, width: Int?) async throws -> URL? {
        try await pictures(wanted.id)[wanted.kind].map { Self.sized($0, width: width) }
    }

    private func pictures(_ id: String) async throws -> [String: URL] {
        let current = Self.current.withLock { $0 }
        if current !== client {
            client = current
            found = [:]
            running = [:]
        }
        if let known = found[id] { return known }
        if let task = running[id] { return try await task.value ?? [:] }
        guard let client else { return [:] }
        let task = Task { () throws -> [String: URL]? in
            let own = client.base.absoluteString, others = ImageLoader.addresses
            // What was found through another of the server's addresses is just as good.
            for address in [own] + (others.contains(own) ? others.filter { $0 != own } : []) {
                if let saved = await DiskCache.shared.read("missing artwork/\(address)/\(id)", as: [String: URL].self) { return saved }
            }
            let best: [String: URL]
            do { best = Self.best(try await client.remoteImages(id)) } catch let error as JellyfinError {
                switch error {
                case .unreachable, .blocked: throw error
                case let .server(status, _) where ImageLoader.isUnreached(status): throw error
                default: return nil
                }
            }
            if !best.isEmpty { await DiskCache.shared.write(best, "missing artwork/\(own)/\(id)") }
            return best
        }
        running[id] = task
        // It's given up when the server is reached at another address meanwhile.
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        // The account may have changed while waiting.
        if client === self.client {
            running[id] = nil
            if case let .success(best?) = result { found[id] = best }
        }
        return try result.get() ?? [:]
    }

    /// Posters and logos with the title on them, and backdrops without. The server lists the best rated first.
    nonisolated static func best(_ list: [RemoteImage]) -> [String: URL] {
        var best: [String: URL] = [:]
        for (kind, isTitled) in [("Primary", true), ("Backdrop", false), ("Logo", true)] {
            let choices = list.filter { $0.type == kind && $0.url != nil }
            best[kind] = (choices.first { ($0.language?.isEmpty == false) == isTitled } ?? choices.first)?.url
        }
        return best
    }

    /// TheMovieDb keeps each picture in a few sizes, and the originals are far bigger than a tile needs.
    nonisolated static func sized(_ url: URL, width: Int?) -> URL {
        guard let width, url.host() == "image.tmdb.org", let size = [500, 780, 1280].first(where: { $0 >= width * 4 / 5 }) else { return url }
        return URL(string: url.absoluteString.replacingOccurrences(of: "/t/p/original/", with: "/t/p/w\(size)/")) ?? url
    }
}

struct RemoteImage: Codable, Sendable {
    var url: URL?
    var type: String?
    var language: String?
}
