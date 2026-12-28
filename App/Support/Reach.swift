import SwiftUI
import Synchronization

/// Whether everything a page asked for could be fetched, so that it can ask again by itself once the server is back.
@MainActor @Observable
final class Reach {
    /// How many times in a row something didn't come because the server couldn't be reached.
    private(set) var misses = 0
    /// How many times in a row only a part was missing.
    private(set) var patches = 0
    /// Goes up whenever something is missing, because the page may not see that `misses` was 0 in between.
    private(set) var marks = 0
    /// How many times in a row something didn't come only once the page had loaded. The waits have to grow then too.
    @ObservationIgnored private var late = 0
    /// How many of the last ones of those took too long.
    @ObservationIgnored private var slow = 0
    @ObservationIgnored private(set) var isBusy = false
    @ObservationIgnored private nonisolated let lost = Atomic(0)
    @ObservationIgnored private nonisolated let came = Atomic(0)
    /// Seerr is a server of its own. What the other one says has nothing to do with it.
    @ObservationIgnored private nonisolated let lostSeerr = Atomic(0)
    /// Whether some of what was missing before has come this time.
    @ObservationIgnored private var hasGained = false

    /// Something that's lost after this long wasn't refused. Either the server is away, or it needs longer than the app waits.
    static var patience = 15.0
    @ObservationIgnored private var began = ContinuousClock.now
    /// Whether nothing has come so far, and that took so long that it says little about the server.
    private var isUnsure: Bool { lost.load(ordering: .relaxed) > 0 && came.load(ordering: .relaxed) == 0 && began.duration(to: .now) > .seconds(Self.patience) }
    /// Asks the server for something small, to find out whether it's there.
    @ObservationIgnored var knock: (@MainActor () async -> Void)?
    /// Whether the page that's loading was missing something the last time.
    static var isAgain: Bool { (current?.misses ?? 0) > 0 }

    /// The page that the running code fetches something for.
    nonisolated static var current: Reach? { Fetching.page }
    private enum Fetching { @TaskLocal static var page: Reach? }
    /// Whether something is missing so far. There's no use in asking for the rest then, and what's here isn't the whole page.
    nonisolated static var isShort: Bool { current.map { $0.lost.load(ordering: .relaxed) > 0 } ?? false }

    /// Every request says how it went, because pages do without some of theirs.
    nonisolated static func note(_ error: (any Error)?) {
        guard let current else { return }
        guard let error else { current.came.add(1, ordering: .relaxed); return }
        if isPassing(error) { _ = error is SeerrError ? current.lostSeerr.add(1, ordering: .relaxed) : current.lost.add(1, ordering: .relaxed) }
    }

    /// Whether the server may well answer the next time. Whatever it says itself stands, such as that the sign-in has expired.
    nonisolated static func isPassing(_ error: any Error) -> Bool {
        switch error as? JellyfinError {
        case .unreachable, .blocked, .server(502 ... 504, _): true
        default: error as? SeerrError == .unreachable
        }
    }

    /// What a page that looks for news by itself does between one time and the next.
    static func rest(_ seconds: Double) async {
        await current?.finish()
        try? await Task.sleep(for: .seconds(seconds))
        current?.begin()
    }

    /// Runs all that it takes to load a page.
    func follow(_ work: () async -> Void) async {
        begin()
        await Fetching.$page.withValue(self) {
            await work()
            await finish()
        }
    }

    /// A part of a long list that was missing is in. What fails after it is something else, and hasn't been tried before.
    func gained() { hasGained = true }

    /// Someone wants something else now, which hasn't been tried yet.
    func startOver() {
        (late, slow) = (0, 0)
        if misses > 0 { (misses, patches) = (0, 0) }
    }

    /// For what's asked for while someone scrolls through a page that has loaded. If that doesn't come, the page asks again as well.
    func later<T>(_ work: () async throws -> T) async throws -> T {
        let start = ContinuousClock.now
        do {
            let found = try await work()
            if !isBusy { (late, slow) = (0, 0) }
            return found
        } catch {
            if Self.isPassing(error) { missed(isSlow: start.duration(to: .now) > .seconds(Self.patience)) }
            throw error
        }
    }

    private func missed(isSlow: Bool) {
        // A page that has given up on something still asks for what's missing from now on.
        if isBusy { lost.add(1, ordering: .relaxed) } else if misses == 0 || patches > 1 {
            (late, slow) = (late + 1, isSlow ? slow + 1 : 0)
            // What takes too long twice isn't asked for again until the connection was gone.
            (misses, patches, marks) = (late, max(1, slow), marks + 1)
        }
    }

    private func begin() {
        guard !Task.isCancelled else { return }
        isBusy = true
        began = .now
        hasGained = false
        lost.store(0, ordering: .relaxed)
        came.store(0, ordering: .relaxed)
        lostSeerr.store(0, ordering: .relaxed)
    }

    private func finish() async {
        // A server that's there and slow would be asked for the same without end.
        if isUnsure, !Task.isCancelled { await knock?() }
        end()
    }

    private func end() {
        // Another one has begun when this one was cancelled.
        guard !Task.isCancelled else { return }
        isBusy = false
        let lacksSeerr = lostSeerr.load(ordering: .relaxed) > 0, isShort = lost.load(ordering: .relaxed) > 0
        patches = isShort && !lacksSeerr && came.load(ordering: .relaxed) > 0 ? (hasGained ? 1 : patches + 1) : 0
        if isShort || lacksSeerr { (misses, marks) = (misses + 1, marks + 1) } else if misses > 0 { misses = 0 }
    }
}

extension View {
    /// Loads a page when it opens and whenever `id` changes. After the server couldn't be reached, the page in front loads again by itself.
    func loads(id: some Hashable, _ work: @escaping @MainActor () async -> Void) -> some View { modifier(Loads(id: id, work: work)) }
}

private struct Loads<ID: Hashable>: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isActivePage) private var isActive
    let id: ID
    let work: @MainActor () async -> Void
    @State private var reach = Reach()
    @State private var tries = 0
    /// How often the connection had come back when the page last loaded.
    @State private var asked = 0
    @State private var last: ID?

    private struct Load: Hashable { let id: ID; let tries: Int }
    private struct Wait: Equatable { let misses: Int; let marks: Int; let isActive: Bool; let reconnections: Int }

    func body(content: Content) -> some View {
        content
            .task(id: Load(id: id, tries: tries)) {
                asked = model.reconnections
                // Without the libraries it's this page that keeps changing it, by asking for them.
                if last != id, !model.libraries.isEmpty { reach.startOver() }
                last = id
                reach.knock = { [model] in if let client = model.client { _ = try? await within(seconds: 3) { try await client.publicInfo() } } }
                await reach.follow(work)
            }
            .task(id: Wait(misses: reach.misses, marks: reach.marks, isActive: isActive, reconnections: model.reconnections)) { await again() }
    }

    /// Waits until the connection is back, or for longer and longer if nothing says so.
    private func again() async {
        // Someone who comes back to the page doesn't wait.
        guard isActive else { return asked = -1 }
        guard reach.misses > 0 else { return }
        let misses = reach.misses
        var isDue = asked != model.reconnections
        // With the rest there twice, the server isn't away, and what's missing may never come.
        if !isDue, reach.patches > 1 { return }
        while !isDue || Platform.isAway {
            try? await Task.sleep(for: .seconds(min(30, pow(2, Double(misses - 1)))))
            if Task.isCancelled { return }
            isDue = true
        }
        // The app couldn't even get the libraries when it started.
        if model.libraries.isEmpty { model.libraryChanged() }
        // Every page is about to load in any case, for example because someone pressed Try again.
        try? await Task.sleep(until: model.reloadsAt + .milliseconds(500))
        if !Task.isCancelled, !reach.isBusy, reach.misses == misses { tries += 1 }
    }
}
