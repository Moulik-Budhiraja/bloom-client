import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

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
        /// Its subtitles and picture are still to come.
        var lacksExtras: Bool?
        /// The connection broke it off, so it goes on by itself once the server is back.
        var isInterrupted: Bool?
        /// When the line it's in was started. What's added while others are on their way joins them.
        var batch: Date?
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
    private var running: [String: Double] = [:] {
        didSet { if running.count != oldValue.count { coming = Set(running.keys) } }
    }
    /// The ones that are on their way.
    private var coming = Set<String>()
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    /// How often each was tried without getting any further.
    @ObservationIgnored private var attempts: [String: Int] = [:]
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    /// Tests don't wait for real.
    @ObservationIgnored var waits: [Double] = [2, 10, 30, 60, 120]
    @ObservationIgnored private var received: [String: Int64] = [:]
    @ObservationIgnored private var pace = Pace()
    @ObservationIgnored private lazy var session = URLSession(configuration: configuration, delegate: Watcher(owner: self), delegateQueue: .main)
    /// On a phone the system carries on with the downloads while the app is away, or not even running.
    @ObservationIgnored private let runsInBackground: Bool
    /// Told when the system has nothing more to say about what it did meanwhile.
    @ObservationIgnored var caughtUp: (() -> Void)?
    @ObservationIgnored private var isSendingPlaces = false
    /// Whether it's known what the system is still doing.
    @ObservationIgnored private var isPickedUp: Bool
    @ObservationIgnored let folder: URL

    init(folder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        runsInBackground = !Platform.isMac && folder == nil
        isPickedUp = !runsInBackground
        self.folder = folder ?? support.appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Downloads")
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: self.folder.appending(path: "downloads.json")), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            all = saved.map { entry in
                var entry = entry
                if !entry.isComplete, entry.failed == nil, !runsInBackground { entry.failed = "Interrupted"; entry.isInterrupted = true }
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
                for (id, task) in found where unfinished.contains(id) {
                    self.tasks[id] = task
                    if task.countOfBytesReceived > 0 { self.received(id, task.countOfBytesReceived, of: task.countOfBytesExpectedToReceive) }
                }
                // Whatever ended meanwhile is reported in the first moments. What nobody has heard of is asked for again.
                try? await Task.sleep(for: .seconds(2))
                self.isPickedUp = true
                if let client = self.client { self.connect(client) }
                self.changed()
            }
        }
    }

    var totalBytes: Int64 { entries.filter(\.isComplete).reduce(0) { $0 + $1.bytes } }

    func entry(for item: String) -> Entry? { entries.first { $0.item.id == item } }
    /// Whether it's on its way. Unlike how far it is, this only changes when it starts and ends.
    func isComing(_ item: String) -> Bool { entry(for: item).map { coming.contains($0.id) } ?? false }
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
        self.client = client
        let batch = isBusy ? current : Date()
        for item in items where entry(for: item.id) == nil || entry(for: item.id)?.failed != nil {
            // One that broke off goes on from where it was. Its file is still the same as long as the server says so.
            var entry = entry(for: item.id) ?? Entry(item: item, fileName: "", account: account)
            entry.failed = nil
            entry.isInterrupted = nil
            entry.batch = batch
            if entry.fileName.isEmpty || !FileManager.default.fileExists(atPath: rest(of: entry).path) { entry.fileName = "" }
            all.removeAll { $0.id == entry.id }
            all.append(entry)
            running[entry.id] = running[entry.id] ?? 0
            attempts[entry.id] = nil
            if !entry.fileName.isEmpty { waiting.append(entry.id) }
        }
        save()
        startNext()
        prepare()
    }

    /// The server can be reached: what was waiting for it goes on.
    func connect(_ client: JellyfinClient) {
        self.client = client
        guard isPickedUp else { return }
        for entry in entries where !entry.isComplete && (entry.failed == nil || entry.isInterrupted == true) && tasks[entry.id] == nil && !waiting.contains(entry.id) && retries[entry.id] == nil {
            change(entry.id) { $0.failed = nil; $0.isInterrupted = nil }
            attempts[entry.id] = nil
            running[entry.id] = running[entry.id] ?? 0
            if !entry.fileName.isEmpty { waiting.append(entry.id) }
        }
        startNext()
        prepare()
    }

    #if os(iOS)
    /// The system has said everything. It puts the app back to sleep once it's told, so what the Lock Screen shows comes first.
    fileprivate func settle() {
        Task {
            for _ in 0 ..< 30 where !isPickedUp || !retries.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            changed()
            try? await Task.sleep(for: .seconds(1))
            caughtUp?()
            caughtUp = nil
        }
    }
    #endif

    private func change(_ id: String, _ work: (inout Entry) -> Void) { if let index = all.firstIndex(where: { $0.id == id }) { work(&all[index]) } }

    /// Looks up what was added, so that each one can start, and then gets what belongs beside it.
    private func prepare() {
        guard preparing == nil, let client else { return }
        preparing = Task {
            #if os(iOS)
            // Looking up a whole season takes a few seconds, which the app may not be on the screen for.
            let time = UIApplication.shared.beginBackgroundTask(withName: "Downloads")
            defer { UIApplication.shared.endBackgroundTask(time) }
            #endif
            while self.client === client, let entry = entries.first(where: { $0.fileName.isEmpty && $0.failed == nil && !$0.isComplete }) { await lookUp(entry, client) }
            while self.client === client, let entry = entries.first(where: { $0.lacksExtras == true && $0.failed == nil }) { await fetchExtras(entry, client) }
            preparing = nil
            // Something else can have been added, or someone else signed in, in the last moment.
            if entries.contains(where: { $0.failed == nil && !$0.isComplete && $0.fileName.isEmpty }) { prepare() }
        }
    }

    private func lookUp(_ entry: Entry, _ client: JellyfinClient) async {
        let full: Item
        do { full = try await client.item(entry.item.id) } catch {
            guard !(error is CancellationError) else { return end(entry.id, "The server can't be reached.", isInterrupted: true) }
            let isAway = [.unreachable, .blocked].contains(error as? JellyfinError)
            return end(entry.id, isAway ? "The server can't be reached." : error.localizedDescription, isInterrupted: isAway)
        }
        // It can have been removed meanwhile.
        guard all.contains(where: { $0.id == entry.id }) else { return }
        var new = Entry(item: full, fileName: "", account: entry.account, place: entry.place)
        new.batch = entry.batch
        new.bytes = new.source?.size ?? 0
        let container = new.source?.container?.split(separator: ",").first.map(String.init)
        let ext = full.path.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? container ?? "mkv"
        new.fileName = client.userID.prefix(8) + "-" + full.id + "." + ext
        new.lacksExtras = true
        change(entry.id) { $0 = new }
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, free < new.bytes {
            return end(entry.id, "There isn't enough space for its \(Format.bytes(new.bytes)).")
        }
        waiting.append(entry.id)
        save()
        startNext()
    }

    /// Subtitles and the picture. The video doesn't wait for them, because the system carries on with that by itself.
    private func fetchExtras(_ entry: Entry, _ client: JellyfinClient) async {
        let name = (entry.fileName as NSString).deletingPathExtension
        var subtitles: [Int: String] = [:], picture: String?
        for stream in entry.source?.subtitles ?? [] where stream.isExternal == true {
            guard let index = stream.index, let source = entry.source?.id else { continue }
            let format = stream.fileFormat
            guard let data = try? await client.data("GET", "/Videos/\(entry.item.id)/\(source)/Subtitles/\(index)/0/Stream.\(format)") else { continue }
            let file = "\(name).\(index).\(format)"
            try? data.write(to: folder.appending(path: file), options: .atomic)
            subtitles[index] = file
        }
        if let url = entry.item.isAudio || entry.item.isBook ? Artwork.poster(entry.item, client: client, width: 480) : Artwork.wide(entry.item, client: client, width: 800),
           let data = await ImageLoader.shared.data(url) {
            picture = name + ".picture"
            try? data.write(to: folder.appending(path: name + ".picture"), options: .atomic)
        }
        change(entry.id) {
            $0.lacksExtras = nil
            if !subtitles.isEmpty { $0.subtitles = subtitles }
            $0.picture = picture
        }
        save()
    }

    /// What there is of a download that broke off, for the system to go on from.
    private func rest(of entry: Entry) -> URL { folder.appending(path: entry.fileName + ".rest") }

    private func startNext() {
        // The system does its own queueing, and must have all of them before the app goes away.
        while runsInBackground || tasks.count < 2 {
            guard let place = waiting.firstIndex(where: { id in all.contains { $0.id == id && (client != nil && $0.account == account || FileManager.default.fileExists(atPath: rest(of: $0).path)) } }) else { break }
            let id = waiting.remove(at: place)
            guard let entry = all.first(where: { $0.id == id }) else { continue }
            let task: URLSessionDownloadTask
            if let data = try? Data(contentsOf: rest(of: entry)) {
                try? FileManager.default.removeItem(at: rest(of: entry))
                task = session.downloadTask(withResumeData: data)
            } else if let client { task = session.downloadTask(with: client.request("GET", "/Items/\(entry.item.id)/Download")) } else { continue }
            task.taskDescription = id
            tasks[id] = task
            task.resume()
        }
        changed()
    }

    func retry(_ entry: Entry, client: JellyfinClient) { add([entry.item], client: client) }

    func remove(item: String) { if let entry = entry(for: item) { remove(entry) } }

    func remove(_ entry: Entry) {
        tasks.removeValue(forKey: entry.id)?.cancel()
        waiting.removeAll { $0 == entry.id }
        retries.removeValue(forKey: entry.id)?.cancel()
        received[entry.id] = nil
        running[entry.id] = nil
        // The folder itself is what a download that hasn't been looked up yet would name.
        for file in [entry.fileName, entry.fileName + ".rest"] + (entry.subtitles ?? [:]).values + [entry.picture].compactMap({ $0 }) where !entry.fileName.isEmpty { try? FileManager.default.removeItem(at: folder.appending(path: file)) }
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
        pace.add(done - (received[id] ?? done))
        received[id] = done
        attempts[id] = nil
        let value = size > 0 ? min(1, Double(done) / Double(size)) : 0
        if abs(value - (running[id] ?? 0)) > 0.005 { running[id] = value }
        changed()
    }

    fileprivate func finished(_ id: String, file: URL) {
        tasks[id] = nil
        running[id] = nil
        received[id] = nil
        guard let index = all.firstIndex(where: { $0.id == id }) else { return startNext() }
        let target = folder.appending(path: all[index].fileName)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.moveItem(at: file, to: target)
            all[index].isComplete = true
            all[index].failed = nil
            all[index].bytes = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? all[index].bytes
        } catch { all[index].failed = error.localizedDescription }
        save()
        startNext()
    }

    /// The connection broke, or the system was told to stop because the app was closed by hand. It goes on from where it was, by itself.
    fileprivate func brokeOff(_ id: String, _ reason: String, rest: Data?) {
        tasks[id] = nil
        guard let entry = all.first(where: { $0.id == id }), !entry.isComplete else { return startNext() }
        if let rest { try? rest.write(to: self.rest(of: entry), options: .atomic) }
        let tried = attempts[id] ?? 0
        guard tried < waits.count else { return end(id, reason, isInterrupted: true) }
        attempts[id] = tried + 1
        retries[id] = Task {
            #if os(iOS)
            // Woken for this moment only: the system waits for the connection by itself.
            let isAway = runsInBackground && UIApplication.shared.applicationState == .background
            #else
            let isAway = false
            #endif
            if !isAway { try? await Task.sleep(for: .seconds(waits[tried])) }
            guard !Task.isCancelled else { return }
            retries[id] = nil
            waiting.append(id)
            startNext()
        }
    }

    fileprivate func end(_ id: String, _ reason: String, isInterrupted: Bool = false) {
        tasks[id] = nil
        running[id] = nil
        received[id] = nil
        change(id) { $0.failed = reason; $0.isInterrupted = isInterrupted ? true : nil }
        save()
        startNext()
    }

    // MARK: The whole line

    /// How everything that's on its way is doing, taken together.
    struct Overview: Equatable, Sendable {
        var title: String
        var done: Int, count: Int, failed: Int
        /// From 0 to 1, and the seconds that are left at the present pace.
        var share: Double
        var left: Double?
        var isOver: Bool
        var isVideo: Bool
    }

    /// Whoever they belong to: the app may have been woken before anyone is signed in.
    private var current: Date { all.compactMap(\.batch).max() ?? .distantPast }

    var overview: Overview? {
        let all = all.filter { $0.batch == current }, line = all.filter { $0.failed == nil }
        guard !all.isEmpty else { return nil }
        let sizes = line.map(\.bytes).filter { $0 > 0 }, usual = sizes.isEmpty ? 1 : sizes.reduce(0, +) / Int64(sizes.count)
        var total = 0.0, done = 0.0
        for entry in line {
            let size = Double(entry.bytes > 0 ? entry.bytes : usual)
            total += size
            done += entry.isComplete ? size : size * (running[entry.id] ?? 0)
        }
        let finished = line.filter(\.isComplete).count, isOver = finished == line.count
        return Overview(title: Self.name(all.map(\.item)), done: finished, count: all.count, failed: all.count - line.count, share: total > 0 ? done / total : 0,
                        left: isOver || sizes.isEmpty ? nil : pace.perSecond.map { (total - done) / $0 }, isOver: isOver, isVideo: all.allSatisfy { $0.item.isVideo })
    }

    /// What several titles are called together: the show or album they're all from, or how many there are.
    static func name(_ items: [Item]) -> String {
        guard items.count > 1 else { return items.first.map { $0.type == "Episode" ? $0.seriesName ?? $0.title : $0.title } ?? "" }
        if let show = items[0].seriesName, items.allSatisfy({ $0.seriesName == show }) { return show }
        if let album = items[0].album, items.allSatisfy({ $0.album == album }) { return album }
        return "\(items.count) \(items.allSatisfy { $0.type == "Movie" } ? "movies" : items.allSatisfy { $0.isAudio } ? "songs" : "downloads")"
    }

    /// Told whenever something moves.
    @ObservationIgnored var onChange: (() -> Void)?
    private func changed() { if isPickedUp { onChange?() } }

    /// How fast it has been going in the last seconds.
    struct Pace {
        private var parts: [(date: Date, bytes: Int64)] = []
        mutating func add(_ bytes: Int64, at date: Date = .now) {
            guard bytes > 0 else { return }
            // They come many times a second.
            if let last = parts.last, date.timeIntervalSince(last.date) < 0.5 { parts[parts.count - 1].bytes += bytes } else { parts.append((date, bytes)) }
            parts.removeAll { date.timeIntervalSince($0.date) > 20 }
        }

        var perSecond: Double? {
            guard let first = parts.first, let last = parts.last, last.date.timeIntervalSince(first.date) >= 2 else { return nil }
            // The first part arrived before the time that's counted.
            return Double(parts.dropFirst().reduce(0) { $0 + $1.bytes }) / last.date.timeIntervalSince(first.date)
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
                switch status {
                // The second is the rest of one that broke off.
                case 200, 206: owner?.finished(id, file: location)
                case 403: owner?.end(id, "Your account can't download.")
                case 500...: owner?.brokeOff(id, "The server returned error \(status).", rest: nil)
                default: owner?.end(id, "The server returned error \(status).")
                }
            }
        }

        #if os(iOS)
        nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
            MainActor.assumeIsolated { owner?.settle() }
        }
        #endif

        nonisolated func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            let id = task.taskDescription ?? "", text = error.localizedDescription, rest = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            MainActor.assumeIsolated { owner?.brokeOff(id, text, rest: rest) }
        }
    }
}
