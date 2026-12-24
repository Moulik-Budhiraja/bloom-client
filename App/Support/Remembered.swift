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

@MainActor @Observable
final class Remembered {
    private(set) var memory = Memory()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var account = ""
    /// What the server hasn't been told yet. It's done again on top of whatever another device left there.
    @ObservationIgnored private var pending: [(inout Memory) -> Void] = []
    @ObservationIgnored private var sending: Task<Void, Never>?

    init(defaults: UserDefaults) { self.defaults = defaults }

    func use(_ client: JellyfinClient?, account: String?) {
        let account = account ?? ""
        if self.account != account {
            self.account = account
            sending?.cancel()
            sending = nil
            pending = []
            memory = defaults.data(forKey: "remembered/" + account).flatMap { try? JSONDecoder().decode(Memory.self, from: $0) } ?? Memory()
        }
        self.client = client
        refresh()
    }

    func change(_ edit: @escaping (inout Memory) -> Void) {
        var new = memory
        edit(&new)
        guard new != memory else { return }
        keep(new)
        pending.append(edit)
        refresh()
    }

    func isHidden(_ item: Item) -> Bool { memory.hidden.contains { $0.item == item.id } }

    /// Gets what other devices have changed and passes on what changed here.
    func refresh() {
        guard sending == nil, let client else { return }
        let account = account
        sending = Task {
            repeat {
                let edits = pending
                guard let theirs = try? await client.memory(), !Task.isCancelled, self.account == account else { break }
                var new = theirs
                for edit in edits { edit(&new) }
                if new != theirs {
                    do { try await client.save(new) } catch { break }
                    guard !Task.isCancelled, self.account == account else { break }
                }
                pending.removeFirst(edits.count)
                for edit in pending { edit(&new) }
                keep(new)
            } while !pending.isEmpty
            if self.account == account, !Task.isCancelled { sending = nil }
        }
    }

    private func keep(_ new: Memory) {
        guard new != memory else { return }
        memory = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: "remembered/" + account) }
    }
}

extension JellyfinClient {
    private struct DisplayPreferences: Codable, Sendable { var client: String?; var customPrefs: [String: String?]? }

    func memory() async throws -> Memory {
        let found: DisplayPreferences = try await get("/DisplayPreferences/bloom", ["userId": userID, "client": "Bloom"])
        let text = found.customPrefs?["bloom"] ?? nil
        return text.flatMap { try? JSONDecoder().decode(Memory.self, from: Data($0.utf8)) } ?? Memory()
    }

    func save(_ memory: Memory) async throws {
        let text = String(decoding: try JSONEncoder().encode(memory), as: UTF8.self)
        try await post("/DisplayPreferences/bloom", ["userId": userID, "client": "Bloom"], body: DisplayPreferences(client: "Bloom", customPrefs: ["bloom": text]))
    }
}
