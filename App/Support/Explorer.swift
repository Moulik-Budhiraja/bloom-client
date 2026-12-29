import Foundation
import Observation
import SwiftUI

/// What the Explore page goes on with below its first rows, a few rows at a time and for as long as someone scrolls.
@MainActor @Observable
final class Explorer {
    private(set) var rows: [TitleRow] = []
    /// Whether there's nothing left to come, which takes hundreds of rows.
    private(set) var isDone = false
    @ObservationIgnored private weak var requests: Requests?
    /// Whether the last few couldn't be had, though Seerr may be there. It gets those from somewhere else.
    @ObservationIgnored private(set) var isStuck = false
    @ObservationIgnored private var plan: [Category]?
    /// How often each was refused.
    @ObservationIgnored private var refusals: [Category: Int] = [:]
    @ObservationIgnored private var running: Task<Void, Never>?

    init(_ requests: Requests) { self.requests = requests }

    static let atOnce = 4

    func reset() {
        running?.cancel()
        running = nil
        plan = nil
        refusals = [:]
        rows = []
        isDone = false; isStuck = false
    }

    /// Someone doesn't want to see any of it.
    func drop(_ category: Category) {
        rows.removeAll { $0.category == category }
        plan?.removeAll { $0 == category }
    }

    /// Adds the next few rows.
    func more() async {
        if let running { return await running.value }
        guard !isDone, let requests, let client = requests.client, requests.isOn else { return }
        // It says itself that it's over, so that nobody who waits for it can ask again before that.
        let task = Task { await add(client, requests); if !Task.isCancelled { running = nil } }
        running = task
        await task.value
    }

    private func add(_ client: SeerrClient, _ requests: Requests) async {
        isStuck = false
        let recommender = requests.recommender, asked = requests.mine, skip = requests.wantedTitles, dismissed = Set(requests.wishes.value.dismissed)
        if plan == nil {
            let new = await recommender.plan(asked: asked, shown: Set(requests.rows.compactMap(\.category)))
            guard !Task.isCancelled else { return }
            plan = new
        }
        // Some kinds have nothing that isn't there already.
        while !Task.isCancelled {
            guard let next = plan?.prefix(Self.atOnce), !next.isEmpty else { isDone = true; return }
            var found: [Category: Recommender.Batch] = [:], refused: [Category] = []
            await withTaskGroup(of: (Category, Result<Recommender.Batch, any Error>).self) { group in
                for category in next {
                    group.addTask { do { return (category, .success(try await recommender.row(category, asked: asked, skip: skip, dismissed: dismissed, client))) } catch { return (category, .failure(error)) } }
                }
                for await (category, answer) in group {
                    switch answer {
                    case let .success(batch): found[category] = batch
                    case let .failure(error): if case SeerrError.refused = error { refused.append(category) }
                    }
                }
            }
            guard !Task.isCancelled, requests.client === client else { return }
            for category in refused { refusals[category, default: 0] += 1 }
            // The ones that didn't come are asked for again, and what's refused after the others. One that never comes isn't worth waiting for.
            let again = refused.filter { refusals[$0]! < 3 }
            plan?.removeAll { found[$0] != nil || refused.contains($0) }
            plan? += again
            isStuck = found.count < next.count
            if found.isEmpty, !(plan?.isEmpty ?? true) { return }
            requests.learn(found.values.flatMap(\.fresh))
            var used = Set((requests.rows + rows).flatMap(\.items).map(\.id)), new: [TitleRow] = []
            for category in next {
                let items = (found[category]?.titles ?? []).compactMap { Item($0) }.filter { !used.contains($0.id) }.prefix(20)
                guard items.count > 5 else { continue }
                used.formUnion(items.map(\.id))
                new.append(TitleRow(title: category.name, items: Array(items), category: category))
            }
            if !new.isEmpty { withAnimation(Motion.arrive) { rows += new }; isStuck = false; return }
            if isStuck, !(plan?.isEmpty ?? true) { return }
        }
    }
}

/// Everything of one kind, a page at a time and for as long as someone scrolls.
@MainActor @Observable
final class CategoryFeed {
    let category: Category
    /// Only shows, only films, or both.
    let shows: Bool?
    private(set) var items: [Item]
    private(set) var isDone = false
    private(set) var failure: String?
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var known: Set<String>
    @ObservationIgnored private var running: Task<Void, Never>?

    /// - Parameter start: what the row it was opened from had, which stays in front.
    init(_ category: Category, shows: Bool? = nil, start: [Item] = []) {
        self.category = category
        self.shows = shows
        let first = start.filter { shows == nil || ($0.type == "Series") == shows }
        items = first
        known = Set(first.map(\.id))
    }

    func more(_ requests: Requests) async {
        if let running { return await running.value }
        guard !isDone, let client = requests.client, requests.isOn else { return }
        let task = Task { await add(client, requests); running = nil }
        running = task
        await task.value
    }

    private func add(_ client: SeerrClient, _ requests: Requests) async {
        var added = 0
        // A page can have only what's there already.
        while added < 18, !isDone {
            do {
                let next = page + 1
                let batch = try await requests.recommender.page(next, of: category, shows: shows, asked: requests.mine, skip: requests.wantedTitles, dismissed: Set(requests.wishes.value.dismissed), client)
                guard !Task.isCancelled, requests.client === client else { return }
                page = next
                requests.learn(batch.fresh)
                let new = batch.titles.compactMap { Item($0) }.filter { item in (category.hasOwned || requests.resolve(item).isListed) && known.insert(item.id).inserted }
                failure = nil
                withAnimation(items.isEmpty ? Motion.arrive : nil) { items += new; isDone = batch.isLast }
                added += new.count
            } catch is CancellationError { return } catch { failure = error.localizedDescription; return }
        }
    }
}
