import Foundation
import UIKit

/// Finds out whether the page the app was installed from has a newer version. Builds without a feed never look.
@MainActor @Observable
final class Updates {
    static let shared = Updates()

    struct Release: Decodable, Equatable {
        var version: String
        /// Opening it makes iOS ask to install the new version over this one.
        var installUrl: URL?
    }

    /// The newer version, when there is one.
    private(set) var ready: Release?
    @ObservationIgnored private let feed: URL?
    @ObservationIgnored private let current: String
    @ObservationIgnored private var checked = Date.distantPast
    @ObservationIgnored private var told: String?

    init(feed: String? = Bundle.main.object(forInfoDictionaryKey: "BloomUpdateFeed") as? String, current: String = Device.version) {
        self.feed = feed.flatMap { $0.isEmpty ? nil : URL(string: $0) }
        self.current = current
    }

    /// Looks at most every six hours. Returns a version the user hasn't heard about yet.
    func check(now: Date = .now) async -> Release? {
        guard let feed, now.timeIntervalSince(checked) > 6 * 3600 else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)),
              (response as? HTTPURLResponse)?.statusCode == 200, let latest = try? JSONDecoder().decode(Release.self, from: data) else { return nil }
        checked = now
        guard latest.installUrl?.scheme == "itms-services", latest.version.compare(current, options: .numeric) == .orderedDescending else { ready = nil; return nil }
        ready = latest
        guard told != latest.version else { return nil }
        told = latest.version
        return latest
    }

    func install() {
        guard let link = ready?.installUrl else { return }
        UIApplication.shared.open(link)
    }
}
