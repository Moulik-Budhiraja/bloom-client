import Foundation
import Observation

/// What the app keeps with the account on the server, so that it's the same on the Mac, the phone and the TV.
struct Memory: Codable, Equatable, Sendable {
    /// Something opened from the search page, or words that were searched for.
    struct Recent: Codable, Equatable, Identifiable, Sendable {
        var words: String?
        var item: String?
        var type: String?
        var name: String?
        var id: String { words.map { "words/" + $0.lowercased() } ?? item ?? "" }

        init(words: String) { self.words = words }
        init(_ item: Item) { self.item = item.id; type = item.type; name = item.name }
        /// Enough of the item to show while the server is asked for the rest.
        var placeholder: Item? { item.map { Item(id: $0, name: name, type: type) } }
    }
    /// An episode that was taken out of Next up. It's back once its show is watched again.
    struct Hidden: Codable, Equatable, Sendable { var item: String; var show: String? }

    var recent: [Recent] = []
    var hidden: [Hidden] = []

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        recent = (try? values.decode([Recent].self, forKey: .recent)) ?? []
        hidden = (try? values.decode([Hidden].self, forKey: .hidden)) ?? []
    }

    static let mostRecent = 12, mostHidden = 200

    mutating func add(_ new: Recent, replacing words: String? = nil) {
        let old = words.map { Recent(words: $0).id }
        recent.removeAll { $0.id == new.id || $0.id == old }
        recent.insert(new, at: 0)
        recent = Array(recent.prefix(Self.mostRecent))
    }

    mutating func hide(_ item: Item) {
        hidden.removeAll { $0.item == item.id }
        hidden.insert(Hidden(item: item.id, show: item.seriesId), at: 0)
        hidden = Array(hidden.prefix(Self.mostHidden))
    }

    mutating func unhide(_ item: Item) { hidden.removeAll { $0.item == item.id || $0.show != nil && $0.show == item.seriesId } }
}

/// What the app keeps about Seerr. It has a place of its own on the server, because the TV app and older versions write back only what they know.
struct Wishes: Codable, Equatable, Sendable {
    /// Where Seerr answered, so that another device finds it from outside too.
    var addresses: [String] = []
    /// Titles that nobody wants to see suggested again, such as "tmdb/movie/603".
    var dismissed: [String] = []

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        addresses = (try? values.decode([String].self, forKey: .addresses)) ?? []
        dismissed = (try? values.decode([String].self, forKey: .dismissed)) ?? []
    }

    static let mostDismissed = 400

    mutating func dismiss(_ id: String) {
        dismissed.removeAll { $0 == id }
        dismissed.insert(id, at: 0)
        dismissed = Array(dismissed.prefix(Self.mostDismissed))
    }
}

typealias Remembered = Shared<Memory>

/// Something small that's the same on every device of an account. It's kept here as well, and sent once the server can be reached.
@MainActor @Observable
final class Shared<Value: Codable & Equatable & Sendable> {
    private(set) var value: Value
    @ObservationIgnored private let empty: Value
    /// What the server keeps it under.
    @ObservationIgnored private let shelf: String
    @ObservationIgnored private let prefix: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var account = ""
    /// What the server hasn't been told yet. It's done again on top of whatever another device left there.
    @ObservationIgnored private var pending: [(inout Value) -> Void] = []
    @ObservationIgnored private var sending: Task<Void, Never>?

    init(_ empty: Value, shelf: String, prefix: String, defaults: UserDefaults) {
        value = empty
        self.empty = empty
        self.shelf = shelf
        self.prefix = prefix
        self.defaults = defaults
    }

    func use(_ client: JellyfinClient?, account: String?) {
        let account = account ?? ""
        if self.account != account {
            self.account = account
            sending?.cancel()
            sending = nil
            pending = []
            value = defaults.data(forKey: prefix + account).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } ?? empty
        }
        self.client = client
        refresh()
    }

    func change(_ edit: @escaping (inout Value) -> Void) {
        var new = value
        edit(&new)
        guard new != value else { return }
        keep(new)
        pending.append(edit)
        refresh()
    }

    var isRefreshing: Bool { sending != nil }

    /// Gets what other devices have changed and passes on what changed here.
    func refresh() {
        guard sending == nil, let client else { return }
        let account = account
        sending = Task {
            repeat {
                let edits = pending
                guard let theirs = try? await client.kept(on: shelf, or: empty), !Task.isCancelled, self.account == account else { break }
                var new = theirs
                for edit in edits { edit(&new) }
                if new != theirs {
                    do { try await client.keep(new, on: shelf) } catch { break }
                    guard !Task.isCancelled, self.account == account else { break }
                }
                pending.removeFirst(edits.count)
                for edit in pending { edit(&new) }
                keep(new)
            } while !pending.isEmpty
            if self.account == account, !Task.isCancelled { sending = nil }
        }
    }

    private func keep(_ new: Value) {
        guard new != value else { return }
        value = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: prefix + account) }
    }
}

extension Shared where Value == Memory {
    convenience init(defaults: UserDefaults) { self.init(Memory(), shelf: "bloom", prefix: "remembered/", defaults: defaults) }
    var memory: Memory { value }
    func isHidden(_ item: Item) -> Bool { memory.hidden.contains { $0.item == item.id } }
}

extension JellyfinClient {
    private struct DisplayPreferences: Codable, Sendable { var client: String?; var customPrefs: [String: String?]? }

    func kept<Value: Decodable>(on shelf: String, or empty: Value, strict: Bool = false) async throws -> Value {
        let found: DisplayPreferences = try await get("/DisplayPreferences/" + shelf, ["userId": userID, "client": "Bloom"])
        let text = found.customPrefs?["bloom"] ?? nil
        if strict, let text { return try JSONDecoder().decode(Value.self, from: Data(text.utf8)) }
        return text.flatMap { try? JSONDecoder().decode(Value.self, from: Data($0.utf8)) } ?? empty
    }

    func keep(_ value: some Encodable, on shelf: String) async throws {
        let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try await post("/DisplayPreferences/" + shelf, ["userId": userID, "client": "Bloom"], body: DisplayPreferences(client: "Bloom", customPrefs: ["bloom": text]))
    }
}
