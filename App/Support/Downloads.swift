import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Films, episodes and music kept on this device.
@MainActor @Observable
final class Downloads {
    static let shared = Downloads()

    struct Entry: Codable, Identifiable, Equatable, Sendable {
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
        /// The size it's made smaller to while it comes in. None is the original.
        var size: DownloadSize?
        /// Smaller copies made by 0.1.7 are in HDR at every size, and don't have this.
        var dropsHDR: Bool?
        var id: String { Self.id(of: item.id, account) }
        static func id(of item: String, _ account: String?) -> String { (account ?? "") + "|" + item }
        /// The version of the title that was downloaded.
        var source: MediaSource? { item.mediaSources?.first { $0.id == item.id } ?? item.mediaSources?.first }
        var conversion: Conversion? { size.flatMap { size in source.flatMap { Conversion(size, of: $0, keepsHDR: dropsHDR != true) } } }
        /// What the player finds in the file. A converted one isn't what the server has anymore.
        var kept: MediaSource? {
            guard let source, let conversion else { return source }
            return conversion.result(of: source, bytes: bytes, subtitles: subtitles ?? [:])
        }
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
    /// The ones that stop where they are, to go on over another address of the server.
    @ObservationIgnored private var moving = Set<String>()
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private(set) var client: JellyfinClient?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    /// How often each was tried without getting any further.
    @ObservationIgnored private var attempts: [String: Int] = [:]
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    /// Tests don't wait for real.
    @ObservationIgnored var waits: [Double] = [2, 10, 30, 60, 120]
    @ObservationIgnored private var received: [String: (bytes: Int64, total: Int64)] = [:]
    /// The ones that show what has come in lately in a moment.
    @ObservationIgnored private var showing = Set<String>()
    @ObservationIgnored private var pace = Pace()
    /// The same for each one on its own.
    @ObservationIgnored private var paces: [String: Pace] = [:]
    @ObservationIgnored private lazy var session = URLSession(configuration: configuration, delegate: Watcher(owner: self), delegateQueue: .main)
    /// On a phone the system carries on with the downloads while the app is away, or not even running.
    @ObservationIgnored private let runsInBackground: Bool
    /// Told when the system has nothing more to say about what it did meanwhile.
    @ObservationIgnored var caughtUp: (() -> Void)?
    @ObservationIgnored private var isSendingPlaces = false
    @ObservationIgnored private var gathering: Task<Void, Never>?
    /// Only one is made smaller at a time, because each takes all that the encoder can do.
    @ObservationIgnored private var converting: (id: String, converter: Converter)?
    /// Why nothing is converted now, such as a film that's playing.
    private(set) var pauses = Set<Pause>()
    enum Pause { case playing, away }
    /// The app isn't on the screen, and what it converts goes on anyway.
    @ObservationIgnored var isAway = false
    /// Whether it's known what the system is still doing.
    @ObservationIgnored private var isPickedUp: Bool
    @ObservationIgnored let folder: URL
    /// What each one looks like in the file, and what it was like then.
    @ObservationIgnored private var written: [String: (entry: Entry, data: Data)] = [:]
    /// How many were put into JSON so far, for the tests.
    @ObservationIgnored private(set) var encoded = 0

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
        let place = self.folder
        Task.detached {
            var place = place, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? place.setResourceValues(values)
        }
        #endif
        // The system can wake the app without anyone looking at it.
        if runsInBackground { pauses = [.away]; pickUp() }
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
        for entry in all where !entry.isComplete && entry.failed == nil { running[entry.id] = 0 }
        let unfinished = all.filter { !$0.isComplete && $0.failed == nil && $0.size == nil }.map(\.id)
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

    /// What the system would make room for.
    var free: Int64? { (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage }
    var totalBytes: Int64 { entries.filter(\.isComplete).reduce(0) { $0 + $1.bytes } }

    func entry(for item: String) -> Entry? { entries.first { $0.item.id == item } }
    /// Whether it's on its way. Unlike how far it is, this only changes when it starts and ends. Every card asks, so it leaves the list alone.
    func isComing(_ item: String) -> Bool { !coming.isEmpty && (coming.contains(Entry.id(of: item, account)) || coming.contains(Entry.id(of: item, nil))) }
    func progress(for item: String) -> Double? { entry(for: item).flatMap { running[$0.id] } }

    /// How many bytes come in each second, and the seconds that are left at that pace. Nothing while it stands still. It changes all the time, so whoever shows it asks again.
    func speed(of entry: Entry, at date: Date = .now) -> (bytes: Double, left: Double?)? {
        guard running[entry.id] != nil, let bytes = paces[entry.id]?.perSecond(at: date) else { return nil }
        let left = Double(entry.bytes - (received[entry.id]?.bytes ?? 0))
        return (bytes, entry.bytes > 0 && left > 0 ? left / bytes : nil)
    }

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

    func add(_ items: [Item], size: DownloadSize? = nil, client: JellyfinClient) {
        self.client = client
        // One that failed in another size has nothing to go on from.
        for item in items { if let old = entry(for: item.id), old.failed != nil, old.size != size { remove(old) } }
        let batch = isBusy ? current : Date()
        for item in items where entry(for: item.id) == nil || entry(for: item.id)?.failed != nil {
            // One that broke off goes on from where it was. Its file is still the same as long as the server says so.
            var entry = entry(for: item.id) ?? Entry(item: item, fileName: "", account: account, size: size)
            entry.failed = nil
            entry.isInterrupted = nil
            entry.batch = batch
            if entry.size == nil, entry.fileName.isEmpty || !FileManager.default.fileExists(atPath: rest(of: entry).path) { entry.fileName = "" }
            all.removeAll { $0.id == entry.id }
            all.append(entry)
            running[entry.id] = running[entry.id] ?? 0
            attempts[entry.id] = nil
            if !entry.fileName.isEmpty, entry.size == nil { waiting.append(entry.id) }
        }
        save()
        startNext()
        prepare()
    }

    /// The server can be reached: what was waiting for it goes on.
    func connect(_ client: JellyfinClient) {
        // What's on its way goes on over the server's new address, from where it was.
        if let old = self.client, old.base != client.base, old.userID == client.userID { converting?.converter.stop() }
        self.client = client
        guard isPickedUp else { return }
        for entry in entries where !moving.contains(entry.id) {
            guard let task = tasks[entry.id], let url = task.originalRequest?.url, url != file(of: entry, on: client) else { continue }
            moving.insert(entry.id)
            // How far it got comes with the news that it stopped.
            task.cancel { _ in }
        }
        for entry in entries where !entry.isComplete && (entry.failed == nil || entry.isInterrupted == true) && tasks[entry.id] == nil && converting?.id != entry.id && !waiting.contains(entry.id) && retries[entry.id] == nil {
            change(entry.id) { $0.failed = nil; $0.isInterrupted = nil }
            attempts[entry.id] = nil
            running[entry.id] = running[entry.id] ?? 0
            if !entry.fileName.isEmpty, entry.size == nil { waiting.append(entry.id) }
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
            preparing = nil
            gather(client)
            // Something else can have been added, or someone else signed in, in the last moment.
            if entries.contains(where: { $0.failed == nil && !$0.isComplete && $0.fileName.isEmpty }) { prepare() }
        }
    }

    /// Gets what belongs beside them, one after the other.
    private func gather(_ client: JellyfinClient) {
        guard gathering == nil else { return }
        gathering = Task {
            #if os(iOS)
            let time = UIApplication.shared.beginBackgroundTask(withName: "Downloads")
            defer { UIApplication.shared.endBackgroundTask(time) }
            #endif
            var tried = Set<String>()
            while self.client === client, let entry = entries.first(where: { $0.lacksExtras == true && $0.failed == nil && !$0.fileName.isEmpty && !tried.contains($0.id) }) {
                tried.insert(entry.id)
                await fetchExtras(entry, client)
            }
            gathering = nil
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
        new.size = entry.size
        new.dropsHDR = entry.size == nil ? nil : true
        if let conversion = new.conversion {
            new.bytes = conversion.bytes(for: full.runtime)
            new.fileName = client.userID.prefix(8) + "-" + full.id + "-\(conversion.size.rawValue).ts"
        } else { new.size = nil }
        new.lacksExtras = true
        change(entry.id) { $0 = new }
        if let free, free > 0, free < new.bytes {
            return end(entry.id, "There isn't enough space for its \(Format.bytes(new.bytes)).")
        }
        if new.size == nil { waiting.append(entry.id) }
        save()
        startNext()
    }

    /// Subtitles and the picture. The video doesn't wait for them, because the system carries on with that by itself.
    private func fetchExtras(_ entry: Entry, _ client: JellyfinClient) async {
        let name = (entry.fileName as NSString).deletingPathExtension
        var picture: String?
        if let url = entry.item.isAudio || entry.item.isBook ? Artwork.poster(entry.item, client: client, width: 480) : Artwork.wide(entry.item, client: client, width: 800),
           let data = await ImageLoader.shared.data(url) {
            picture = name + ".picture"
            try? data.write(to: folder.appending(path: name + ".picture"), options: .atomic)
        }
        if let picture { change(entry.id) { $0.picture = picture }; save() }
        for stream in Self.subtitles(of: entry) {
            guard let index = stream.index, let source = entry.source?.id, entry.subtitles?[index] == nil else { continue }
            let format = stream.fileFormat
            // The server reads the whole film to take them out of it.
            var request = client.request("GET", "/Videos/\(entry.item.id)/\(source)/Subtitles/\(index)/0/Stream.\(format)")
            request.timeoutInterval = 1800
            guard let (data, response) = try? await URLSession.shared.data(for: request) else {
                // It asks again once the server is back.
                if all.contains(where: { $0.id == entry.id }) { continue } else { return }
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty, all.contains(where: { $0.id == entry.id }) else { continue }
            let file = "\(name).\(index).\(format)"
            try? data.write(to: folder.appending(path: file), options: .atomic)
            change(entry.id) { $0.subtitles = ($0.subtitles ?? [:]).merging([index: file]) { $1 } }
            save()
        }
        change(entry.id) { $0.lacksExtras = nil }
        save()
    }

    /// The ones that don't come with the video. Taking one out of a film keeps the server busy for a while, so then it's only those
    /// someone here is likely to read.
    static func subtitles(of entry: Entry, languages: [String] = Locale.preferredLanguages) -> [MediaStream] {
        guard let source = entry.source else { return [] }
        let beside = source.subtitles.filter { $0.isExternal == true }
        guard let conversion = entry.conversion else { return beside }
        let known = Set((languages.map { Locale(identifier: $0) } + [conversion.audio?.language].compactMap { $0 }.map { Locale(identifier: $0) }).compactMap { $0.language.languageCode?.identifier(.alpha3) })
        func isKnown(_ stream: MediaStream) -> Bool { stream.language.flatMap { Locale(identifier: $0).language.languageCode?.identifier(.alpha3) }.map(known.contains) ?? true }
        let inside = source.subtitles.filter { $0.isExternal != true && $0.isTextSubtitleStream != false }
        let wanted = inside.filter { $0.index == source.defaultSubtitleStreamIndex } + inside.filter { $0.isForced == true || $0.isDefault == true } + inside.filter(isKnown)
        var seen = Set<Int>()
        return beside + wanted.filter { $0.index.map { seen.insert($0).inserted } ?? false }.prefix(6)
    }

    // MARK: Making them smaller

    func pause(_ reason: Pause, _ isOn: Bool) {
        guard isOn != pauses.contains(reason) else { return }
        if isOn { pauses.insert(reason); converting?.converter.stop() } else { pauses.remove(reason); startNext() }
    }

    /// Whether something is being made smaller, or would be if nothing were in the way.
    var convertsNow: Bool { nextToConvert != nil || converting != nil }
    /// The one it's at.
    var converts: Entry? { converting.flatMap { now in all.first { $0.id == now.id } } ?? nextToConvert }
    private var nextToConvert: Entry? { entries.first { $0.size != nil && !$0.isComplete && $0.failed == nil && !$0.fileName.isEmpty && retries[$0.id] == nil } }

    private func convertNext() {
        guard converting == nil, pauses.isEmpty, let client, let entry = nextToConvert, let source = entry.source, let conversion = entry.conversion else { return }
        let url = client.url("/Videos/\(entry.item.id)/stream\(source.fileExtension)", ["static": "true", "mediaSourceId": source.id, "tag": source.eTag, "deviceId": client.deviceID])
        let seconds = source.runTimeTicks.map { Double($0) / ticksPerSecond } ?? entry.item.runtime, bytes = entry.bytes
        let job = Converter.Job(url: url, headers: "Authorization: MediaBrowser Token=\"\(client.token ?? "")\"", conversion: conversion, track: conversion.track(in: source),
                                file: folder.appending(path: entry.fileName), seconds: seconds)
        let converter = Converter()
        converting = (entry.id, converter)
        Task {
            var start: Double?
            let end = await converter.run(job) { [weak self] place in
                guard let self, converting?.converter === converter, seconds > 0 else { return }
                let tried = attempts[entry.id]
                received(entry.id, Int64(min(0.999, place / seconds) * Double(bytes)), of: 0)
                // What was already there says nothing about whether it works now.
                if start == nil || place < start! + 2 { start = start ?? place; attempts[entry.id] = tried }
            }
            converting = nil
            // It can have been removed, which leaves the file to the converter until it lets go.
            guard let now = all.first(where: { $0.id == entry.id }), now.size == entry.size else {
                if !all.contains(where: { $0.fileName == entry.fileName }) { try? FileManager.default.removeItem(at: job.file) }
                return startNext()
            }
            switch end {
            case .finished: converted(entry.id, job.file)
            case .stopped: startNext()
            case let .brokeOff(reason): brokeOff(entry.id, reason, rest: nil)
            case let .failed(reason): if isAway { brokeOff(entry.id, reason, rest: nil) } else { self.end(entry.id, reason) }
            }
        }
    }

    private func converted(_ id: String, _ file: URL) {
        running[id] = nil
        received[id] = nil
        paces[id] = nil
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? nil
        change(id) { $0.isComplete = true; $0.failed = nil; $0.bytes = size ?? $0.bytes }
        save()
        startNext()
    }

    /// What there is of a download that broke off, for the system to go on from.
    private func rest(of entry: Entry) -> URL { folder.appending(path: entry.fileName + ".rest") }

    private func file(of entry: Entry, on client: JellyfinClient) -> URL { client.url("/Items/\(entry.item.id)/Download") }

    /// The system goes on with a download only at the address it began with, which is written in what it keeps of it.
    static func moved(_ rest: Data, to url: URL) -> Data {
        // The same on every address: /Items/{id}/Download.
        let end = "/" + url.pathComponents.suffix(3).joined(separator: "/")
        func moved(_ value: Any) -> Any {
            switch value {
            case let text as String: text.hasPrefix("http") && text.hasSuffix(end) ? url.absoluteString : text
            case let list as [Any]: list.map(moved)
            case let fields as [String: Any]: fields.mapValues(moved)
            case let data as Data where data.starts(with: Data("bplist".utf8)): self.moved(data, to: url)
            default: value
            }
        }
        guard let fields = try? PropertyListSerialization.propertyList(from: rest, format: nil) else { return rest }
        return (try? PropertyListSerialization.data(fromPropertyList: moved(fields), format: .binary, options: 0)) ?? rest
    }

    private func startNext() {
        // The system does its own queueing, and must have all of them before the app goes away.
        while runsInBackground || tasks.count < 2 {
            guard let place = waiting.firstIndex(where: { id in all.contains { $0.id == id && (client != nil && $0.account == account || FileManager.default.fileExists(atPath: rest(of: $0).path)) } }) else { break }
            let id = waiting.remove(at: place)
            guard let entry = all.first(where: { $0.id == id }) else { continue }
            let task: URLSessionDownloadTask
            if let data = try? Data(contentsOf: rest(of: entry)) {
                try? FileManager.default.removeItem(at: rest(of: entry))
                let own = entry.account == account ? client : nil
                task = session.downloadTask(withResumeData: own.map { Self.moved(data, to: file(of: entry, on: $0)) } ?? data)
            } else if let client { task = session.downloadTask(with: client.request("GET", "/Items/\(entry.item.id)/Download")) } else { continue }
            task.taskDescription = id
            tasks[id] = task
            task.resume()
        }
        convertNext()
        changed()
    }

    func retry(_ entry: Entry, client: JellyfinClient) { add([entry.item], size: entry.size, client: client) }

    func remove(item: String) { if let entry = entry(for: item) { remove(entry) } }

    func remove(_ entry: Entry) {
        tasks.removeValue(forKey: entry.id)?.cancel()
        moving.remove(entry.id)
        if converting?.id == entry.id { converting?.converter.stop() }
        waiting.removeAll { $0 == entry.id }
        retries.removeValue(forKey: entry.id)?.cancel()
        received[entry.id] = nil
        paces[entry.id] = nil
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
        let before = received[id]?.bytes
        // One that was removed can still be heard of.
        guard before != nil || all.contains(where: { $0.id == id }) else { return }
        let new = done - (before ?? done)
        pace.add(new)
        paces[id, default: Pace()].add(new)
        received[id] = (done, total)
        attempts[id] = nil
        // Pieces come hundreds of times a second, and showing one goes through the whole list. So it's done five times a second, and at once for the first bit and the end.
        guard let before, before > 0, done != total else { return show(id) }
        guard showing.insert(id).inserted else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            showing.remove(id)
            show(id)
        }
    }

    private func show(_ id: String) {
        guard let (done, total) = received[id], let index = all.firstIndex(where: { $0.id == id }) else { return }
        let size = total > 0 ? total : all[index].bytes
        if total > 0, all[index].bytes != total { all[index].bytes = total }
        let value = size > 0 ? min(1, Double(done) / Double(size)) : 0
        // The first bit counts however small it is, because until then it seems to wait. So does the last.
        let shown = running[id] ?? 0
        if abs(value - shown) > 0.005 || (shown == 0 && value > 0) || (value == 1 && shown < 1) { running[id] = value }
        changed()
    }

    fileprivate func finished(_ id: String, file: URL) {
        moving.remove(id)
        tasks[id] = nil
        running[id] = nil
        received[id] = nil
        paces[id] = nil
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
        let isMoving = moving.remove(id) != nil
        tasks[id] = nil
        paces[id] = nil
        guard let entry = all.first(where: { $0.id == id }), !entry.isComplete else { return startNext() }
        if let rest { try? rest.write(to: self.rest(of: entry), options: .atomic) }
        if isMoving { waiting.insert(id, at: 0); return startNext() }
        let tried = attempts[id] ?? 0
        // The system can keep the encoder from an app that isn't on the screen. It goes on once the app is back.
        if entry.size != nil, tried > 0, isAway { attempts[id] = nil; pause(.away, true); return startNext() }
        guard tried < waits.count else { return end(id, reason, isInterrupted: true) }
        attempts[id] = tried + 1
        retries[id] = Task {
            #if os(iOS)
            // Woken for this moment only: the system waits for the connection by itself.
            let isAway = runsInBackground && UIApplication.shared.applicationState == .background
            #else
            let isAway = false
            #endif
            if !isAway || entry.size != nil { try? await Task.sleep(for: .seconds(waits[tried])) }
            guard !Task.isCancelled else { return }
            retries[id] = nil
            if entry.size == nil { waiting.append(id) }
            startNext()
        }
    }

    fileprivate func end(_ id: String, _ reason: String, isInterrupted: Bool = false) {
        moving.remove(id)
        tasks[id] = nil
        running[id] = nil
        received[id] = nil
        paces[id] = nil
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
        /// Everything that's left is made smaller on this device.
        var onlyConverts = false
        /// What has to happen before it goes on.
        var waits: Wait?
        var isPaused: Bool { waits != nil }
        /// The size of all of it, or 0 while that isn't known, and whether it's an estimate.
        var bytes: Int64 = 0, isAbout = false
        /// What comes in each second now. None while it stands still.
        var speed: Double?
        /// The one whose pictures stand for all of them.
        var item: Item?
        enum Wait { case app, video, server }
    }

    /// Whoever they belong to: the app may have been woken before anyone is signed in.
    private var current: Date { all.compactMap(\.batch).max() ?? .distantPast }

    var overview: Overview? {
        let newest = current
        return overview(of: all.filter { $0.batch == newest }, pace)
    }

    /// Only what this device makes smaller, which the system shows by itself.
    var conversions: Overview? {
        let batch = converts?.batch ?? current
        return overview(of: all.filter { $0.batch == batch && $0.size != nil }, converting.flatMap { paces[$0.id] } ?? Pace())
    }

    private func overview(of all: [Entry], _ pace: Pace) -> Overview? {
        // What the connection broke off goes on by itself, so it hasn't failed.
        let line = all.filter { $0.failed == nil || $0.isInterrupted == true }, rest = line.filter { !$0.isComplete }
        guard !all.isEmpty else { return nil }
        let sizes = line.map(\.bytes).filter { $0 > 0 }, usual = sizes.isEmpty ? 1 : sizes.reduce(0, +) / Int64(sizes.count)
        var total = 0.0, done = 0.0
        for entry in line {
            let size = Double(entry.bytes > 0 ? entry.bytes : usual)
            total += size
            done += entry.isComplete ? size : size * (running[entry.id] ?? 0)
        }
        let onlyConverts = !rest.isEmpty && rest.allSatisfy { $0.size != nil }
        let waits: Overview.Wait? = rest.isEmpty ? nil : rest.allSatisfy { $0.failed != nil } ? .server : !onlyConverts || pauses.isEmpty ? nil : pauses.contains(.away) ? .app : .video
        let speed = rest.isEmpty || waits != nil ? nil : pace.perSecond(at: .now)
        return Overview(title: Self.name(all.map(\.item)), done: line.count - rest.count, count: all.count, failed: all.count - line.count, share: total > 0 ? done / total : 0,
                        left: sizes.isEmpty ? nil : speed.map { (total - done) / $0 }, isOver: rest.isEmpty, isVideo: all.allSatisfy { $0.item.isVideo },
                        onlyConverts: onlyConverts, waits: waits, bytes: sizes.count == line.count ? sizes.reduce(0, +) : 0, isAbout: rest.contains { $0.size != nil }, speed: speed,
                        item: all.first { !$0.fileName.isEmpty }?.item)
    }

    /// What several titles are called together: the show or album they're all from, or how many there are.
    nonisolated static func name(_ items: [Item]) -> String {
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

        /// The same as it's seen at a moment: nothing once nothing has come in for a while.
        func perSecond(at date: Date) -> Double? { parts.last.flatMap { date.timeIntervalSince($0.date) < 6 ? perSecond : nil } }
    }

    /// The whole list every time. The details of a film take 40 KB, so only what isn't the same as the last time is put into JSON again.
    private func save() {
        var list = Data("[".utf8), parts: [String: (entry: Entry, data: Data)] = [:]
        for entry in all {
            let old = written[entry.id]
            guard let data = old?.entry == entry ? old?.data : encode(entry) else { return }
            if !parts.isEmpty { list.append(UInt8(ascii: ",")) }
            list.append(data)
            parts[entry.id] = (entry, data)
        }
        written = parts
        list.append(UInt8(ascii: "]"))
        try? list.write(to: folder.appending(path: "downloads.json"), options: .atomic)
    }

    private func encode(_ entry: Entry) -> Data? {
        encoded += 1
        return try? JSONEncoder().encode(entry)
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
