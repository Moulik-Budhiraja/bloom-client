import Foundation

/// Reads what the home page last showed while the app is still starting, so that it's there in the first frame.
/// The system takes about as long to put up the first window as this takes, which makes it free.
@MainActor
enum HeadStart {
    private final class Found: @unchecked Sendable {
        let lock = NSLock()
        var home: HomeData?
        var libraries: [Item]?
    }
    private struct Begun { var account: String; var found: Found; var group: DispatchGroup; var landed: @MainActor ([Item]) -> Void }
    private static var begun: Begun?

    /// The covers someone sees first, noted for the next start.
    nonisolated static func coversKey(_ account: String) -> String { "covers/" + account }

    static func begin(account: String, landed: @escaping @MainActor ([Item]) -> Void) {
        let found = Found(), group = DispatchGroup(), queue = DispatchQueue.global(qos: .userInteractive)
        begun = Begun(account: account, found: found, group: group, landed: landed)
        queue.async(group: group) {
            let home: HomeData? = DiskCache.shared.readNow("home/" + account)
            found.lock.withLock { found.home = home }
        }
        queue.async(group: group) {
            let libraries: [Item]? = DiskCache.shared.readNow("views/" + account)
            found.lock.withLock { found.libraries = libraries }
        }
        queue.async(group: group) {
            let covers: [URL] = DiskCache.shared.readNow(coversKey(account)) ?? []
            DispatchQueue.concurrentPerform(iterations: covers.count) { ImageLoader.warm(covers[$0]) }
        }
    }

    /// Hands over what was found. It rarely has to wait, and never for long.
    static func land(within seconds: Double = 0.12) {
        guard let begun else { return }
        self.begun = nil
        _ = begun.group.wait(timeout: .now() + seconds)
        let (home, libraries) = begun.found.lock.withLock { (begun.found.home, begun.found.libraries) }
        guard let home, let libraries else { return }
        PageStore.shared.set(home, "home/" + begun.account, date: .distantPast)
        begun.landed(libraries)
        Stopwatch.launch("head start landed")
    }
}
