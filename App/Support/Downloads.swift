import Foundation
import Observation

/// Films, episodes and music kept on this device.
@MainActor @Observable
final class Downloads {
    static let shared = Downloads()

    struct Entry: Codable, Identifiable, Sendable {
        var item: Item
        var fileName: String
        var bytes: Int64 = 0
        var isComplete = false
        var failed: String?
        /// Whose download this is. Everyone signed in on this device has their own.
        var account: String?
        /// Subtitles the server keeps beside the video, by stream index.
        var subtitles: [Int: String]?
        var picture: String?
        /// How far this was watched while the server couldn't be told.
        var place: Place?
        var id: String { (account ?? "") + "|" + item.id }
        /// The version of the title that was downloaded.
        var source: MediaSource? { item.mediaSources?.first { $0.id == item.id } ?? item.mediaSources?.first }
    }

    struct Place: Codable, Hashable, Sendable {
        var seconds: Double
        var isFinished: Bool
        var date: Date
    }

    /// The signed-in account, which decides what `entries` holds.
    var account: String?
    var entries: [Entry] { all.filter { $0.account == nil || $0.account == account } }
    var isBusy: Bool { entries.contains { running[$0.id] != nil } }

    private var all: [Entry] = []
    private var running: [String: Double] = [:]
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var waiting: [(Entry, URLRequest)] = []
    @ObservationIgnored private lazy var session = URLSession(configuration: configuration, delegate: Watcher(owner: self), delegateQueue: .main)
    /// On a phone the system carries on with the downloads while the app is away, or not even running.
    @ObservationIgnored private let runsInBackground: Bool
    /// Told when the system has nothing more to say about what it did meanwhile.
    @ObservationIgnored var caughtUp: (() -> Void)?
    @ObservationIgnored private var isSendingPlaces = false
    @ObservationIgnored let folder: URL

    init(folder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        runsInBackground = !Platform.isMac && folder == nil
        self.folder = folder ?? support.appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Downloads")
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: self.folder.appending(path: "downloads.json")), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            all = saved.map { entry in
                var entry = entry
                if !entry.isComplete, entry.failed == nil, !runsInBackground { entry.failed = "Interrupted" }
                return entry
            }
        }
        #if os(iOS)
        // They can be fetched again, so they don't belong in a backup.
        var place = self.folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        #endif
        if runsInBackground { pickUp() }
    }

    private var configuration: URLSessionConfiguration {
        guard runsInBackground else { return .default }
        let configuration = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "Bloom") + ".downloads")
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.sessionSendsLaunchEvents = true
        return configuration
    }

    /// Finds the downloads the system kept going while the app wasn't running.
    private func pickUp() {
        let unfinished = all.filter { !$0.isComplete && $0.failed == nil }.map(\.id)
        for id in unfinished { running[id] = 0 }
        session.getAllTasks { found in
            let found = found.compactMap { task in (task as? URLSessionDownloadTask).flatMap { task in task.taskDescription.map { ($0, task) } } }
            Task { @MainActor in
                for (id, task) in found where unfinished.contains(id) { self.tasks[id] = task }
                // Whatever ended meanwhile is reported in the first moments.
                try? await Task.sleep(for: .seconds(2))
                for id in unfinished where self.tasks[id] == nil {
                    self.running[id] = nil
                    if let index = self.all.firstIndex(where: { $0.id == id }), !self.all[index].isComplete, self.all[index].failed == nil { self.all[index].failed = "Interrupted" }
                }
                self.save()
            }
        }
    }

    var totalBytes: Int64 { entries.filter(\.isComplete).reduce(0) { $0 + $1.bytes } }

    func entry(for item: String) -> Entry? { entries.first { $0.item.id == item } }
    func progress(for item: String) -> Double? { entry(for: item).flatMap { running[$0.id] } }

    func file(for item: String) -> URL? {
        guard let entry = entry(for: item), entry.isComplete else { return nil }
        let url = folder.appending(path: entry.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func subtitle(_ index: Int, for item: String) -> URL? { entry(for: item)?.subtitles?[index].map { folder.appending(path: $0) } }

    func picture(for item: String) -> URL? { entry(for: item)?.picture.map { folder.appending(path: $0) } }

    /// What follows a downloaded item among the other downloads: the rest of its show or album.
    func companions(of item: Item) -> [Item] {
        guard file(for: item.id) != nil else { return [] }
        let others = entries.filter(\.isComplete).map(\.item).filter { other in
            switch item.type {
            case "Episode": other.type == "Episode" && other.seriesId != nil && other.seriesId == item.seriesId
            case "Audio": other.type == "Audio" && other.albumId != nil && other.albumId == item.albumId
            default: false
            }
        }
        guard others.contains(where: { $0.id == item.id }) else { return [entry(for: item.id)?.item ?? item] }
        return others.sorted { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }
    }

    func add(_ items: [Item], client: JellyfinClient) {
        let owner = account
        Task {
            for item in items where entry(for: item.id) == nil || entry(for: item.id)?.failed != nil {
                guard let full = try? await client.item(item.id) else { continue }
                var entry = Entry(item: full, fileName: "", account: owner)
                let container = entry.source?.container?.split(separator: ",").first.map(String.init)
                let ext = full.path.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? container ?? "mkv"
                let name = client.userID.prefix(8) + "-" + full.id
                entry.fileName = name + "." + ext
                entry.bytes = entry.source?.size ?? 0
                for stream in entry.source?.subtitles ?? [] where stream.isExternal == true {
                    guard let index = stream.index, let source = entry.source?.id else { continue }
                    let format = stream.fileFormat
                    guard let data = try? await client.data("GET", "/Videos/\(full.id)/\(source)/Subtitles/\(index)/0/Stream.\(format)") else { continue }
                    let file = "\(name).\(index).\(format)"
                    try? data.write(to: folder.appending(path: file), options: .atomic)
                    entry.subtitles = (entry.subtitles ?? [:]).merging([index: file]) { $1 }
                }
                if let url = full.isAudio || full.isBook ? Artwork.poster(full, client: client, width: 480) : Artwork.wide(full, client: client, width: 800),
                   let data = await ImageLoader.shared.data(url) {
                    entry.picture = name + ".picture"
                    try? data.write(to: folder.appending(path: name + ".picture"), options: .atomic)
                }
                all.removeAll { $0.id == entry.id }
                all.append(entry)
                running[entry.id] = 0
                waiting.append((entry, client.request("GET", "/Items/\(full.id)/Download")))
            }
            save()
            startNext()
        }
    }

    private func startNext() {
        // The system does its own queueing, and must have all of them before the app goes away.
        while runsInBackground || tasks.count < 2, !waiting.isEmpty {
            let (entry, request) = waiting.removeFirst()
            let task = session.downloadTask(with: request)
            task.taskDescription = entry.id
            tasks[entry.id] = task
            task.resume()
        }
    }

    func retry(_ entry: Entry, client: JellyfinClient) { add([entry.item], client: client) }

    func remove(item: String) { if let entry = entry(for: item) { remove(entry) } }

    func remove(_ entry: Entry) {
        tasks.removeValue(forKey: entry.id)?.cancel()
        waiting.removeAll { $0.0.id == entry.id }
        running[entry.id] = nil
        for file in [entry.fileName] + (entry.subtitles ?? [:]).values + [entry.picture].compactMap({ $0 }) { try? FileManager.default.removeItem(at: folder.appending(path: file)) }
        all.removeAll { $0.id == entry.id }
        save()
        startNext()
    }

    // MARK: Watching without the server

    /// Remembers how far a download was watched, to tell the server later.
    func keepPlace(_ seconds: Double, of item: String, isFinished: Bool, date: Date = .now) {
        guard let id = entry(for: item)?.id, let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].place = Place(seconds: seconds, isFinished: isFinished, date: date)
        save()
    }

    /// Tells the server what was watched without it, unless the title has been watched elsewhere since.
    func sendPlaces(to client: JellyfinClient) async {
        guard !isSendingPlaces else { return }
        isSendingPlaces = true
        defer { isSendingPlaces = false }
        struct Stopped: Encodable, Sendable { let itemId: String; let mediaSourceId: String?; let positionTicks: Int64 }
        for entry in entries {
            guard let place = entry.place, let current = try? await client.item(entry.item.id) else { continue }
            let seen = current.userData?.lastPlayedDate.flatMap(parseDate) ?? .distantPast
            if seen < place.date {
                let position = place.isFinished ? entry.item.runTimeTicks ?? 0 : Int64(place.seconds * ticksPerSecond)
                guard (try? await client.post("/Sessions/Playing/Stopped", body: Stopped(itemId: entry.item.id, mediaSourceId: entry.source?.id, positionTicks: position))) != nil else { continue }
            }
            if let index = all.firstIndex(where: { $0.id == entry.id }), all[index].place == place { all[index].place = nil }
            save()
        }
    }

    // MARK: Progress

    fileprivate func received(_ id: String, _ done: Int64, of total: Int64) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let size = total > 0 ? total : all[index].bytes
        if total > 0, all[index].bytes != total { all[index].bytes = total }
        let value = size > 0 ? min(1, Double(done) / Double(size)) : 0
        if abs(value - (running[id] ?? 0)) > 0.005 { running[id] = value }
    }

    fileprivate func finished(_ id: String, file: URL?, error: String?) {
        tasks[id] = nil
        running[id] = nil
        defer { save(); startNext() }
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        if let file {
            let target = folder.appending(path: all[index].fileName)
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.moveItem(at: file, to: target)
                all[index].isComplete = true
                all[index].failed = nil
                all[index].bytes = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? all[index].bytes
            } catch { all[index].failed = error.localizedDescription }
        } else {
            all[index].failed = error ?? "The download failed."
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: folder.appending(path: "downloads.json"), options: .atomic)
    }

    @MainActor private final class Watcher: NSObject, URLSessionDownloadDelegate {
        weak var owner: Downloads?
        init(owner: Downloads) { self.owner = owner }

        nonisolated func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten done: Int64, totalBytesExpectedToWrite total: Int64) {
            let id = task.taskDescription ?? ""
            MainActor.assumeIsolated { owner?.received(id, done, of: total) }
        }

        nonisolated func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let id = task.taskDescription ?? "", status = (task.response as? HTTPURLResponse)?.statusCode ?? 200
            // The system deletes the file when this returns, so the move has to happen now.
            MainActor.assumeIsolated {
                owner?.finished(id, file: status == 200 ? location : nil, error: status == 200 ? nil : status == 403 ? "Your account can't download." : "The server returned error \(status).")
            }
        }

        #if os(iOS)
        nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
            MainActor.assumeIsolated { owner?.caughtUp?(); owner?.caughtUp = nil }
        }
        #endif

        nonisolated func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error, (error as? URLError)?.code != .cancelled else { return }
            let id = task.taskDescription ?? "", text = error.localizedDescription
            MainActor.assumeIsolated { owner?.finished(id, file: nil, error: text) }
        }
    }
}
