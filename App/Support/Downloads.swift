import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Films, episodes and music kept on this device.
@MainActor @Observable
final class Downloads {
    /// Tests put one in its place that has a folder of its own.
    static var shared = Downloads()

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
        /// What's coming in of it is only the rest.
        var isResumed: Bool?
        /// Too many of its pictures are damaged for the video hardware, so mpv makes it smaller.
        var isDamaged: Bool?
        /// Smaller copies made by 0.1.7 are in HDR at every size, and don't have this.
        var dropsHDR: Bool?
        /// A new download of the same film must ignore replies about a cancelled one.
        /// Older entries still use the name their background transfer was given.
        var downloadID: String?
        var id: String { downloadID ?? key }
        /// Every copy has its own transfer, but the card only knows the account and the title.
        var key: String { Self.key(of: item.id, account) }
        static func key(of item: String, _ account: String?) -> String { (account ?? "") + "|" + item }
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
    private var running: [String: (key: String, share: Double)] = [:] {
        didSet { if running.count != oldValue.count { coming = Set(running.values.map(\.key)) } }
    }
    /// The ones that are on their way.
    private var coming = Set<String>()
    @ObservationIgnored var tasks: [String: URLSessionDownloadTask] = [:]
    /// The ones that stop where they are, to go on over another address of the server.
    @ObservationIgnored private var moving = Set<String>()
    @ObservationIgnored private var waiting: [String] = []
    /// Who reaches the server for each account. The others' downloads go on while someone else is signed in.
    @ObservationIgnored private var clients: [String: JellyfinClient] = [:]
    var client: JellyfinClient? { clients[account ?? ""] }
    private func client(of entry: Entry) -> JellyfinClient? {
        let id = entry.account ?? account ?? ""
        if clients[id] == nil { clients[id] = knows?(id) }
        return clients[id]
    }
    /// Who would be asked for an account that hasn't reached its server yet.
    @ObservationIgnored var knows: ((String) -> JellyfinClient?)?
    /// The system asks for the app whether a server has a file ready.
    @ObservationIgnored private var questions: [String: URLSessionDownloadTask] = [:]
    nonisolated private static let question = "ready?"
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var lookingUp: (id: String, client: JellyfinClient)?
    /// How often each was tried without getting any further.
    @ObservationIgnored private var attempts: [String: Int] = [:]
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    /// The ones whose server is being asked for the file. Each keeps its place meanwhile, or those that haven't begun would all get ahead of it.
    @ObservationIgnored private var asking = Set<String>()
    private func stopTrying(_ id: String) { retries.removeValue(forKey: id)?.cancel(); asking.remove(id) }
    /// Tests don't wait for real.
    @ObservationIgnored var waits: [Double] = [2, 10, 30, 60, 120]
    /// How many seconds of a video have ever been made smaller. The same few again and again are no progress.
    @ObservationIgnored private var reached: [String: Double] = [:]
    /// Goes up whenever one of them gets further than it ever was.
    @ObservationIgnored private(set) var steps = 0
    /// The ones the video hardware gives up on although nobody took it away, so mpv makes them.
    @ObservationIgnored private var withoutHardware = Set<String>()
    /// The ones that couldn't be made while the app was away. The others don't wait for them, and they're tried again on the screen.
    @ObservationIgnored private var aside = Set<String>()
    @ObservationIgnored private var isClosing = false
    @ObservationIgnored private var received: [String: (bytes: Int64, total: Int64)] = [:]
    /// Downloads with a progress update due in the next 200 ms.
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
    @ObservationIgnored private var gathersAgain = false
    /// Only one is made smaller at a time, because each takes all that the encoder can do.
    @ObservationIgnored private var converting: (id: String, converter: Converter)?
    /// Why nothing is converted now, such as a film that's playing.
    private(set) var pauses = Set<Pause>()
    enum Pause { case playing, away }
    /// A film that's playing has little in store and needs the connection for itself.
    @ObservationIgnored private var isHeld = false
    /// The app isn't on the screen, and what it converts goes on anyway.
    @ObservationIgnored var isAway = false { didSet { if !isAway, !aside.isEmpty { aside = []; startNext() } } }
    /// Whether it's known what the system is still doing.
    @ObservationIgnored private var isPickedUp: Bool
    @ObservationIgnored let folder: URL
    /// The JSON for each download and the entry it came from.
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
        for entry in all where !entry.isComplete && entry.failed == nil { begin(entry) }
        session.getAllTasks { found in
            let found = found.compactMap { task in (task as? URLSessionDownloadTask).flatMap { task in task.taskDescription.map { ($0, task) } } }
            Task { @MainActor in
                // One that's over is still listed until it has been reported.
                for (id, task) in found where task.state == .running || task.state == .suspended {
                    if id.hasPrefix(Self.question) { self.questions[String(id.dropFirst(Self.question.count))] = task; continue }
                    guard let entry = self.all.first(where: { $0.id == id }), !entry.isComplete, entry.size == nil else { continue }
                    // Whatever was said about it before, it's on its way.
                    self.change(id) { $0.failed = nil; $0.isInterrupted = nil }
                    self.begin(entry)
                    self.tasks[id] = task
                    // The app may have ended while a film needed the connection.
                    if !self.isHeld { task.resume() }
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
    func isComing(_ item: String) -> Bool { !coming.isEmpty && (coming.contains(Entry.key(of: item, account)) || coming.contains(Entry.key(of: item, nil))) }
    func progress(for item: String) -> Double? { entry(for: item).flatMap { running[$0.id]?.share } }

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

    private func begin(_ entry: Entry) {
        guard running[entry.id] == nil else { return }
        var share = 0.0
        if !runsInBackground, isOriginal(entry), entry.bytes > 0, let place = place(of: entry) {
            share = min(1, Double(place.bytes) / Double(entry.bytes))
        }
        running[entry.id] = (entry.key, share)
    }

    func add(_ items: [Item], size: DownloadSize? = nil, client: JellyfinClient) {
        clients[account ?? ""] = client
        // One that failed in another size has nothing to go on from.
        for item in items { if let old = entry(for: item.id), old.failed != nil, old.size != size { remove(old) } }
        let batch = isBusy ? current : Date()
        for item in items where entry(for: item.id) == nil || entry(for: item.id)?.failed != nil {
            // One that broke off goes on from where it was. Its file is still the same as long as the server says so.
            var entry = entry(for: item.id) ?? Entry(item: item, fileName: "", account: account, size: size, downloadID: UUID().uuidString)
            entry.failed = nil
            entry.isInterrupted = nil
            entry.batch = batch
            // One that hasn't begun is looked up again, and whether there's room for it.
            if entry.size == nil ? !isPartlyThere(entry) : bytesThere(of: entry) == nil { entry.fileName = "" }
            all.removeAll { $0.id == entry.id }
            all.append(entry)
            begin(entry)
            attempts[entry.id] = nil
            if !entry.fileName.isEmpty, entry.size == nil { goOn(entry.id, "The server can't be reached.") }
        }
        save()
        startNext()
        prepare()
    }

    /// The server can be reached: what was waiting for it goes on.
    func connect(_ client: JellyfinClient) {
        // Nobody has to wait any longer to try again.
        for entry in entries {
            stopTrying(entry.id)
            // While the app is asleep, the system is the one that asks.
            if !isAsleep { questions.removeValue(forKey: entry.id)?.cancel() }
        }
        // What's on its way goes on over the server's new address, from where it was.
        if let old = self.client, old.base != client.base, old.userID == client.userID { converting?.converter.stop(); gathering?.cancel() }
        clients[account ?? ""] = client
        // The others on this server are somewhere else now as well.
        for (id, old) in clients where id != account ?? "" { if let now = knows?(id), now.base != old.base || now.token != old.token { clients[id] = now } }
        guard isPickedUp else { return }
        for entry in all where !moving.contains(entry.id) {
            guard let task = tasks[entry.id], let url = task.originalRequest?.url, let own = self.client(of: entry), url != file(of: entry, on: own) || isTooLate(task, for: own) else { continue }
            moving.insert(entry.id)
            // How far it got comes with the news that it stopped.
            task.cancel { _ in }
        }
        // Another account's originals go on as well, as long as it's known how to reach its server.
        for entry in all where isOpen(entry) && (entry.account == account || isOriginal(entry) && self.client(of: entry) != nil) && tasks[entry.id] == nil && converting?.id != entry.id && !waiting.contains(entry.id) && retries[entry.id] == nil {
            change(entry.id) { $0.failed = nil; $0.isInterrupted = nil }
            attempts[entry.id] = nil
            begin(entry)
            if isOriginal(entry) { waiting.append(entry.id) }
        }
        // It connects twice in a row when the app starts. The ones it was just asking about would be last then.
        let begun = Set(all.filter(isPartlyThere).map(\.id))
        waiting = waiting.filter(begun.contains) + waiting.filter { !begun.contains($0) }
        save()
        startNext()
        prepare()
    }

    /// Whether it would ask with a sign-in that isn't good anymore. What's coming in already keeps coming, and gets the new one when it breaks off.
    /// On a phone the system asks again by itself, with the old one, and forgets what's there when that's refused. So those move as well.
    private func isTooLate(_ task: URLSessionTask, for client: JellyfinClient) -> Bool {
        guard runsInBackground || task.countOfBytesReceived == 0, let token = client.token, let sign = task.originalRequest?.value(forHTTPHeaderField: "X-Emby-Authorization") else { return false }
        return !sign.contains("Token=\"\(token)\"")
    }

    /// Returns once it's known what the system still does, and what moves to another address of the server has let go of the old one.
    func pickedUp() async { for _ in 0 ..< 50 where !isPickedUp || !moving.isEmpty { try? await Task.sleep(for: .milliseconds(100)) } }

    /// The app can stand still from any moment on. What it would have tried again itself, the system does, and what it had given up on for now as well.
    func handOver() {
        guard runsInBackground else { return }
        for entry in all where isOpen(entry) && isOriginal(entry) && tasks[entry.id] == nil && questions[entry.id] == nil && client(of: entry) != nil {
            stopTrying(entry.id)
            change(entry.id) { $0.failed = nil; $0.isInterrupted = nil }
            begin(entry)
            if !waiting.contains(entry.id) { waiting.append(entry.id) }
        }
        save()
        startNext(after: Self.rest)
    }

    /// Whether it isn't done yet and can go on at some point.
    private func isOpen(_ entry: Entry) -> Bool { !entry.isComplete && (entry.failed == nil || entry.isInterrupted == true) }
    /// Whether it comes as it is, and it's known what it's called.
    private func isOriginal(_ entry: Entry) -> Bool { entry.size == nil && !entry.fileName.isEmpty }

    /// Whether an original is on its way, whoever it belongs to.
    var isLoading: Bool { !tasks.isEmpty }
    /// Whether anything comes in, or would if no film were in the way.
    var takesConnection: Bool { isLoading || converting != nil }

    /// Keeps what there is of the originals for the next start. On a phone the system has it.
    func close() async {
        guard !runsInBackground, !isClosing else { return }
        isClosing = true
        retries.values.forEach { $0.cancel() }
        // The delegate gets either the last bytes or the information needed to resume.
        tasks.values.forEach { $0.cancel { _ in } }
        while !tasks.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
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
        guard let client else { return }
        // A lookup at the old address could outlast the time iOS gave us to resume the downloads.
        if let old = lookingUp?.client, old.base != client.base || old.token != client.token || old.userID != client.userID,
           entries.contains(where: needsLookUp) { preparing?.cancel() }
        guard preparing == nil else { return }
        preparing = Task {
            #if os(iOS)
            // Looking up a whole season takes a few seconds, which the app may not be on the screen for.
            let time = DownloadBackgroundTask()
            defer { time.end() }
            #endif
            while !Task.isCancelled, self.client === client, let entry = entries.first(where: needsLookUp) {
                lookingUp = (entry.id, client)
                await lookUp(entry, client)
                lookingUp = nil
            }
            preparing = nil
            if let now = self.client { gather(now) }
            // Something else can have been added, or someone else signed in, in the last moment.
            if entries.contains(where: needsLookUp) { prepare() }
        }
    }

    /// The room for everything that's still to come. How much is missing of an original that was begun earlier is only known once more of it comes in.
    private var needed: Int64 {
        // What someone began who has signed out since doesn't come anymore, and nobody else sees it.
        let gone = Set(all.compactMap(\.account)).filter { $0 != account && (knows == nil ? clients[$0] : knows?($0)) == nil }
        return all.filter { isOpen($0) && !$0.fileName.isEmpty }.reduce(0) { sum, entry in
            if let owner = entry.account, owner != account, tasks[entry.id] == nil, gone.contains(owner) || entry.failed != nil { return sum }
            if entry.size != nil { return sum + max(0, entry.bytes - (bytesThere(of: entry) ?? 0)) }
            if let received = received[entry.id]?.bytes { return sum + max(0, entry.bytes - received) }
            return (tasks[entry.id] != nil ? entry.isResumed == true : isPartlyThere(entry)) ? sum : sum + entry.bytes
        }
    }

    /// How much there is of one that's being made smaller.
    private func bytesThere(of entry: Entry) -> Int64? {
        guard !entry.fileName.isEmpty else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: entry.fileName).path)[.size] as? Int64) ?? nil
    }

    private func needsLookUp(_ entry: Entry) -> Bool { entry.fileName.isEmpty && entry.failed == nil && !entry.isComplete && retries[entry.id] == nil }

    /// Gets what belongs beside them, one after the other.
    private func gather(_ client: JellyfinClient) {
        guard gathering == nil else { gathersAgain = true; return }
        gathering = Task {
            #if os(iOS)
            let time = DownloadBackgroundTask()
            defer { time.end() }
            #endif
            var tried = Set<String>()
            while self.client === client, let entry = entries.first(where: { $0.lacksExtras == true && $0.failed == nil && !$0.fileName.isEmpty && !tried.contains($0.id) }) {
                tried.insert(entry.id)
                await fetchExtras(entry, client)
            }
            gathering = nil
            // The server was found again meanwhile, maybe at another address.
            if gathersAgain { gathersAgain = false; if let now = self.client { gather(now) } }
        }
    }

    private func lookUp(_ entry: Entry, _ client: JellyfinClient) async {
        let full: Item
        do { full = try await client.item(entry.item.id) } catch {
            guard !Task.isCancelled, all.contains(where: { $0.id == entry.id }) else { return }
            // A server that's starting says that it's busy, and one that can't be reached can be back in a minute.
            let isExpired = (error as? JellyfinError) == .unauthorized, isPassing = error is CancellationError || (error as? JellyfinError)?.isPassing == true, isBusy = if case .server = error as? JellyfinError { true } else { false }
            // It's asked again at the address that was found meanwhile.
            if self.client !== client, isPassing || isExpired { return }
            let reason = isPassing && !isBusy ? "The server can't be reached." : error.localizedDescription
            return isPassing && isAway ? brokeOff(entry.id, reason, rest: nil) : end(entry.id, reason, isInterrupted: isPassing || isExpired)
        }
        // It can have been removed or moved to a new address meanwhile.
        guard !Task.isCancelled, all.contains(where: { $0.id == entry.id }) else { return }
        var new = Entry(item: full, fileName: "", account: entry.account, place: entry.place, downloadID: entry.downloadID)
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
        if let free, free > 0, free < needed {
            return end(entry.id, "There isn't enough space for its \(Format.bytes(new.bytes)).")
        }
        if new.size == nil { waiting.append(entry.id) }
        save()
        startNext()
    }

    /// Subtitles and the picture. The video doesn't wait for them, because the system carries on with that by itself.
    private func fetchExtras(_ entry: Entry, _ client: JellyfinClient) async {
        let name = (entry.fileName as NSString).deletingPathExtension
        /// It can have been removed, and added again in another size.
        func isHere() -> Bool { all.contains { $0.id == entry.id && $0.fileName == entry.fileName } }
        var picture: String?
        if let url = entry.item.isAudio || entry.item.isBook ? Artwork.poster(entry.item, client: client, width: 480) : Artwork.wide(entry.item, client: client, width: 800),
           let data = await ImageLoader.shared.data(url), ImageLoader.decode(data, maxPixels: 64) != nil, isHere() {
            picture = name + ".picture"
            try? data.write(to: folder.appending(path: name + ".picture"), options: .atomic)
        }
        if let picture { change(entry.id) { $0.picture = picture }; save() }
        // One that has none is done. Otherwise the server is only away.
        var isAll = true
        if picture == nil, entry.picture == nil, (try? await client.item(entry.item.id)) == nil { isAll = false }
        for stream in Self.subtitles(of: entry) {
            guard let index = stream.index, let source = entry.source?.id, entry.subtitles?[index] == nil else { continue }
            let format = stream.fileFormat
            // The server reads the whole film to take them out of it.
            var request = client.request("GET", "/Videos/\(entry.item.id)/\(source)/Subtitles/\(index)/0/Stream.\(format)")
            request.timeoutInterval = 1800
            let answer = try? await URLSession.shared.data(for: request), status = (answer?.1 as? HTTPURLResponse)?.statusCode ?? 0
            // A network that wants a sign-in first answers with its own page.
            let isPage = status == 200 && answer?.1.mimeType == "text/html"
            guard isHere() else { return }
            guard status == 200, !isPage, let data = answer?.0, !data.isEmpty else {
                // It asks again once the server is back. One it can't take out of the film answers with 500 every time.
                if isPage || [0, 401, 408, 429, 502, 503, 504].contains(status) { isAll = false }
                continue
            }
            let file = "\(name).\(index).\(format)"
            try? data.write(to: folder.appending(path: file), options: .atomic)
            change(entry.id) { $0.subtitles = ($0.subtitles ?? [:]).merging([index: file]) { $1 } }
            save()
        }
        if isAll, isHere() { change(entry.id) { $0.lacksExtras = nil } }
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

    /// Leaves the connection to a film that's playing until it has enough in store again. It takes seconds, so nothing has to start over.
    func hold(_ isOn: Bool) {
        guard isOn != isHeld else { return }
        isHeld = isOn
        for task in tasks.values { if isOn { task.suspend() } else { task.resume() } }
        converting?.converter.hold(isOn)
        if !isOn { startNext() }
    }

    /// Whether anything still has to be made smaller, even if it waits for the connection right now.
    /// The one it's at goes on while someone else is signed in as well.
    var hasToConvert: Bool { (entries + all.filter { $0.id == converting?.id }).contains { $0.size != nil && !$0.isComplete && $0.failed == nil && !aside.contains($0.id) } }
    /// What can go on without anyone looking, whoever it belongs to while nobody is signed in.
    private var open: [Entry] { (account == nil ? all : entries).filter { isOpen($0) && !aside.contains($0.id) } }
    var hasMore: Bool { !open.isEmpty }
    /// Whether any of that is made smaller, which keeps the processor busy.
    var hasHardWork: Bool { open.contains { $0.size != nil } }
    /// Whether something is being made smaller, or would be if nothing were in the way.
    var convertsNow: Bool { nextToConvert != nil || converting != nil }
    /// The one it's at, or that it goes on with once the server is back.
    var converts: Entry? { converting.flatMap { now in all.first { $0.id == now.id } } ?? nextToConvert ?? entries.first { $0.size != nil && !$0.isComplete && $0.failed == nil && !aside.contains($0.id) } }
    private var nextToConvert: Entry? { entries.first { $0.size != nil && !$0.isComplete && $0.failed == nil && !$0.fileName.isEmpty && retries[$0.id] == nil && !aside.contains($0.id) } }

    private func convertNext() {
        guard converting == nil, pauses.isEmpty, !isHeld, let entry = nextToConvert, let client, let source = entry.source, let conversion = entry.conversion else { return }
        let url = client.url("/Videos/\(entry.item.id)/stream\(source.fileExtension)", ["static": "true", "mediaSourceId": source.id, "tag": source.eTag, "deviceId": client.deviceID])
        let seconds = source.runTimeTicks.map { Double($0) / ticksPerSecond } ?? entry.item.runtime, bytes = entry.bytes
        let job = Converter.Job(url: url, headers: "Authorization: MediaBrowser Token=\"\(client.token ?? "")\"", conversion: conversion, track: conversion.track(in: source),
                                file: folder.appending(path: entry.fileName), seconds: seconds, waits: Array(waits.prefix(3)))
        let converter = Converter(usesHardware: entry.isDamaged != true && !withoutHardware.contains(entry.id))
        converting = (entry.id, converter)
        Task {
            var before = reached[entry.id], furthest = 0.0
            let end = await converter.run(job) { [weak self] place in
                guard let self, converting?.converter === converter, seconds > 0 else { return }
                let tried = attempts[entry.id]
                received(entry.id, Int64(min(0.999, place / seconds) * Double(bytes)), of: 0)
                // What was already there says nothing about whether it works now.
                before = before ?? place
                if place > max(before!, furthest) { steps += 1 }
                furthest = max(furthest, place)
                if place < before! + 2 { attempts[entry.id] = tried }
            }
            converting = nil
            // It can have been removed, which leaves the file to the converter until it lets go.
            guard let now = all.first(where: { $0.id == entry.id }), now.size == entry.size else {
                if !all.contains(where: { $0.fileName == entry.fileName }) { try? FileManager.default.removeItem(at: job.file) }
                return startNext()
            }
            reached[entry.id] = FileManager.default.fileExists(atPath: job.file.path) ? max(before ?? 0, furthest) : nil
            if converter.isDamaged { change(entry.id) { $0.isDamaged = true }; save() }
            switch end {
            case .finished: converted(entry.id, job.file)
            case .changed: self.end(entry.id, "The file changed on the server. Download it again.")
            case .stopped: startNext()
            case let .brokeOff(reason): brokeOff(entry.id, reason, rest: nil)
            case .takenAway: brokeOff(entry.id, "It was interrupted.", rest: nil, isTakenAway: true)
            // Outside the screen it can be the hardware as well, and only the next try on the screen shows which.
            case let .failed(reason): if isAway { brokeOff(entry.id, reason, rest: nil, isTakenAway: true, isAlone: true) } else { self.end(entry.id, reason) }
            }
        }
    }

    private func converted(_ id: String, _ file: URL) {
        running[id] = nil
        received[id] = nil
        paces[id] = nil
        reached[id] = nil
        withoutHardware.remove(id)
        steps += 1
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? nil
        change(id) { $0.isComplete = true; $0.failed = nil; $0.bytes = size ?? $0.bytes }
        save()
        startNext()
    }

    /// What there is of a download that broke off, for the system to go on from.
    private func rest(of entry: Entry) -> URL { folder.appending(path: entry.fileName + ".rest") }
    private func isPartlyThere(_ entry: Entry) -> Bool { !entry.fileName.isEmpty && FileManager.default.fileExists(atPath: rest(of: entry).path) }
    private func part(of entry: Entry) -> URL { folder.appending(path: entry.fileName + ".part") }

    /// Where the system expects the file, and how much of it was there when the download stopped.
    private func place(of entry: Entry, from data: Data? = nil) -> (file: URL, bytes: Int64)? {
        guard !runsInBackground, let data = data ?? (try? Data(contentsOf: rest(of: entry))), let archive = try? NSKeyedUnarchiver(forReadingFrom: data),
              let fields = archive.decodeObject(of: [NSDictionary.self, NSString.self, NSNumber.self, NSData.self, NSDate.self], forKey: "NSKeyedArchiveRootObjectKey") as? [String: Any],
              let name = fields["NSURLSessionResumeInfoTempFileName"] as? String, name.hasPrefix("CFNetworkDownload_"), name.hasSuffix(".tmp"), !name.contains("/"),
              let bytes = fields["NSURLSessionResumeBytesReceived"] as? Int64, bytes > 0 else { return nil }
        return (FileManager.default.temporaryDirectory.appending(path: name), bytes)
    }

    /// The Mac clears temporary files on restart. Keep the bytes beside the instructions for resuming.
    /// Returns the whole file if the last bytes arrived just as the app quit.
    private func keep(_ data: Data, of entry: Entry, task: URLSessionDownloadTask?) -> URL? {
        let part = part(of: entry)
        guard let place = place(of: entry, from: data) else {
            // Quitting again before anything arrives shouldn't replace a good copy.
            if runsInBackground || !FileManager.default.fileExists(atPath: part.path) { try? data.write(to: rest(of: entry), options: .atomic) }
            return nil
        }
        guard let size = try? FileManager.default.attributesOfItem(atPath: place.file.path)[.size] as? Int64, size >= place.bytes,
              (try? data.write(to: rest(of: entry), options: .atomic)) != nil else { return nil }
        guard rename(place.file.path, part.path) == 0 else {
            // The system still has the file. An older copy no longer matches.
            try? FileManager.default.removeItem(at: part)
            return nil
        }
        // The server can replace a film before the catalog or the progress bar has its new size.
        guard size == place.bytes, let task, task.countOfBytesExpectedToReceive == task.countOfBytesReceived,
              Self.isWhole(size, response: task.response, received: task.countOfBytesReceived) else { return nil }
        return part
    }

    /// A complete response can still be only part of a film.
    nonisolated static func isWhole(_ size: Int64, response: URLResponse?, received: Int64) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        guard let header = response.value(forHTTPHeaderField: "Content-Length"), let length = Int64(header),
              length > 0, length <= size else { return false }
        switch JellyfinClient.status(of: response) {
        case 200: return length == size && received == size
        case 206:
            // A resumed task can count the bytes it already had.
            return (received == length || received == size) && lastPartLength(response, size: size) == length
        default: return false
        }
    }

    /// Give the system a copy only once the server is ready. Keep the original in case the request still fails.
    private func bringBack(_ entry: Entry) -> Data? {
        guard let data = try? Data(contentsOf: rest(of: entry)) else { return nil }
        guard let place = place(of: entry, from: data) else {
            try? FileManager.default.removeItem(at: rest(of: entry))
            return data
        }
        let part = part(of: entry)
        if FileManager.default.fileExists(atPath: part.path) {
            try? FileManager.default.removeItem(at: place.file)
            if clonefile(part.path, place.file.path, 0) != 0 { rename(part.path, place.file.path) }
        }
        // The system appends to the file, so its length must match the offset in the request.
        let size = try? FileManager.default.attributesOfItem(atPath: place.file.path)[.size] as? Int64
        if let size, size >= place.bytes, truncate(place.file.path, place.bytes) == 0 { return data }
        forget(entry)
        received[entry.id] = nil
        running[entry.id] = (entry.key, 0)
        return nil
    }

    private func forget(_ entry: Entry) {
        guard isOriginal(entry) else { return }
        if let data = try? Data(contentsOf: rest(of: entry)) {
            if let place = place(of: entry, from: data) { try? FileManager.default.removeItem(at: place.file) }
            else { session.downloadTask(withResumeData: data).cancel() }
            try? FileManager.default.removeItem(at: rest(of: entry))
        }
        if !runsInBackground { try? FileManager.default.removeItem(at: part(of: entry)) }
    }

    private func file(of entry: Entry, on client: JellyfinClient) -> URL { client.url("/Items/\(entry.item.id)/Download") }

    /// The system goes on with a download only at the address it began with and with the same sign-in, which are written in what it keeps of it.
    static func moved(_ rest: Data, to url: URL, as sign: String? = nil) -> Data {
        // The same on every address: /Items/{id}/Download.
        let end = "/" + url.pathComponents.suffix(3).joined(separator: "/")
        func again(_ text: String) -> String {
            guard let start = text.range(of: "YnBsaXN0")?.lowerBound, let data = Data(base64Encoded: String(text[start...]), options: .ignoreUnknownCharacters) else { return text }
            return text[..<start] + self.moved(data, to: url, as: sign).base64EncodedString()
        }
        func moved(_ value: Any) -> Any {
            switch value {
            // The headers that are really sent are in there once more, as text that has to be decoded first.
            case let text as String where text.contains("YnBsaXN0"): again(text)
            case let text as String: text.hasPrefix("http") && text.hasSuffix(end) ? url.absoluteString : text.hasPrefix("MediaBrowser ") ? sign ?? text : text
            case let list as [Any]: list.map(moved)
            case let fields as [String: Any]: fields.mapValues(moved)
            case let data as Data where data.starts(with: Data("bplist".utf8)): self.moved(data, to: url, as: sign)
            default: value
            }
        }
        guard let fields = try? PropertyListSerialization.propertyList(from: rest, format: nil) else { return rest }
        return (try? PropertyListSerialization.data(fromPropertyList: moved(fields), format: .binary, options: 0)) ?? rest
    }

    /// Goes on with what's already there of an original once the server has its file ready. Any other answer has the system forget what's there.
    private func goOn(_ id: String, after wait: Double = 0, _ reason: String) {
        stopTrying(id)
        /// What's there, and who can be asked about it.
        func known() -> (entry: Entry, client: JellyfinClient)? {
            guard let entry = all.first(where: { $0.id == id }), isOriginal(entry), isPartlyThere(entry), let own = client(of: entry) else { return nil }
            return (entry, own)
        }
        // The app can be put to sleep again before it hears anything.
        if isAsleep, let known = known() { return ask(known.entry, known.client, after: wait) }
        // Only one of the two asks. The app would take no notice of what the system hears, and nobody would ask again.
        questions.removeValue(forKey: id)?.cancel()
        if wait == 0, known() != nil { asking.insert(id) }
        retries[id] = Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            if let known = known() {
                asking.insert(id)
                let status = await known.client.fileStatus(of: known.entry.item.id)
                guard !Task.isCancelled else { return }
                retries[id] = nil
                asking.remove(id)
                return hear(id, status, reason)
            }
            retries[id] = nil
            asking.remove(id)
            guard let entry = all.first(where: { $0.id == id }) else { return }
            if entry.fileName.isEmpty { return prepare() }
            // Without anyone signed in, it waits in the line.
            if entry.size == nil { waiting.append(id) }
            startNext()
        }
    }

    /// The same while the app is asleep. The system asks, and wakes the app with the answer.
    private func ask(_ entry: Entry, _ client: JellyfinClient, after wait: Double) {
        let request = client.firstByte(of: entry.item.id)
        if let old = questions[entry.id] { if old.originalRequest?.url == request.url { return } else { old.cancel() } }
        let task = session.downloadTask(with: request)
        task.taskDescription = Self.question + entry.id
        if wait > 0 { task.earliestBeginDate = .now + wait }
        questions[entry.id] = task
        task.resume()
    }

    fileprivate func answered(_ id: String, _ task: URLSessionTask, _ status: Int?) {
        // The app was opened meanwhile and went on by itself.
        if let known = questions[id], known !== task { return }
        questions[id] = nil
        guard let entry = all.first(where: { $0.id == id }), !entry.isComplete, entry.failed == nil, tasks[id] == nil, retries[id] == nil, !waiting.contains(id) else { return }
        hear(id, status, "The server can't be reached.")
    }

    /// - Parameter status: What the server said about the file. Nothing if it couldn't be asked.
    private func hear(_ id: String, _ status: Int?, _ reason: String) {
        switch status {
        case 200, 206:
            waiting.insert(id, at: 0)
            startNext(ready: id)
        case 401: end(id, "Your sign-in has expired.", isInterrupted: true)
        // The disk it's on can be away, or the title is really gone. What's there stays until someone decides.
        case let status? where !JellyfinError.server(status, "").isPassing: end(id, "The server returned error \(status).", isInterrupted: true)
        default:
            brokeOff(id, reason, rest: nil)
            // The others don't wait for this one.
            startNext()
        }
    }

    /// - Parameters:
    ///   - wait: How many seconds the system waits with them.
    ///   - ready: The one whose file the server has just been asked for.
    private func startNext(after wait: Double = 0, ready: String? = nil) {
        guard !isClosing else { return }
        // The system does its own queueing, and must have all of them before the app goes away. While a film needs the connection, they wait here.
        let isHanded = wait > 0
        while !isHeld || isHanded, runsInBackground || tasks.count + asking.count < 2 {
            guard let place = waiting.firstIndex(where: { id in
                guard let entry = all.first(where: { $0.id == id }), client(of: entry) != nil else { return false }
                // It takes them in this order, so what's partly there already comes first.
                return !runsInBackground || asking.isEmpty || isHanded || id == ready || isPartlyThere(entry)
            }) else { break }
            let id = waiting.remove(at: place)
            guard let entry = all.first(where: { $0.id == id }), let own = client(of: entry) else { continue }
            // One that hasn't been tried yet has no reason to wait.
            let wait = attempts[id] == nil ? 0 : wait
            if id != ready, isPartlyThere(entry) {
                if isHanded { ask(entry, own, after: wait) } else { goOn(id, "The server can't be reached.") }
                continue
            }
            let data = bringBack(entry), task: URLSessionDownloadTask
            if let data {
                task = session.downloadTask(withResumeData: Self.moved(data, to: file(of: entry, on: own), as: own.authorization))
            } else { task = session.downloadTask(with: own.request("GET", "/Items/\(entry.item.id)/Download")) }
            // Once the app is started again, only this tells one that has only just gone on from one that hasn't begun.
            if (entry.isResumed == true) != (data != nil) { change(id) { $0.isResumed = data == nil ? nil : true }; save() }
            task.taskDescription = id
            if wait > 0 { task.earliestBeginDate = .now + wait }
            tasks[id] = task
            if !isHeld { task.resume() }
        }
        convertNext()
        changed()
    }

    func retry(_ entry: Entry, client: JellyfinClient) {
        guard self.entry(for: entry.item.id)?.id == entry.id else { return }
        add([entry.item], size: entry.size, client: client)
    }

    func remove(item: String) { if let entry = entry(for: item) { remove(entry) } }

    func remove(_ entry: Entry) {
        guard let entry = all.first(where: { $0.id == entry.id }) else { return }
        // An unanswered request about this episode would hold up the rest of its season.
        if lookingUp?.id == entry.id { preparing?.cancel() }
        tasks.removeValue(forKey: entry.id)?.cancel()
        questions.removeValue(forKey: entry.id)?.cancel()
        moving.remove(entry.id)
        if converting?.id == entry.id { converting?.converter.stop() }
        waiting.removeAll { $0 == entry.id }
        stopTrying(entry.id)
        received[entry.id] = nil
        paces[entry.id] = nil
        running[entry.id] = nil
        reached[entry.id] = nil
        attempts[entry.id] = nil
        aside.remove(entry.id)
        withoutHardware.remove(entry.id)
        forget(entry)
        // The folder itself is what a download that hasn't been looked up yet would name.
        for file in [entry.fileName] + (entry.subtitles ?? [:]).values + [entry.picture].compactMap({ $0 }) where !entry.fileName.isEmpty { try? FileManager.default.removeItem(at: folder.appending(path: file)) }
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
        let shown = running[id]?.share ?? 0
        if abs(value - shown) > 0.005 || (shown == 0 && value > 0) || (value == 1 && shown < 1) { running[id] = (all[index].key, value) }
        changed()
    }

    /// A 206 reply can end cleanly before the last byte. The system joins a resumed transfer
    /// to the bytes it already had, so the file on disk must have the full length by now.
    private static func hasLastPart(_ response: URLResponse?, file: URL) -> Bool {
        guard let response = response as? HTTPURLResponse,
              let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64 else { return false }
        return lastPartLength(response, size: size) != nil
    }

    /// The requested range must finish at the end of the file. A server can pad the offsets with zeros.
    private nonisolated static func lastPartLength(_ response: HTTPURLResponse, size: Int64) -> Int64? {
        guard size > 0, let range = response.value(forHTTPHeaderField: "Content-Range")?.lowercased(), range.hasPrefix("bytes ") else { return nil }
        let parts = range.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Int64(parts[1]) == size else { return nil }
        let ends = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard ends.count == 2, let start = Int64(ends[0]), start >= 0, start < size, Int64(ends[1]) == size - 1 else { return nil }
        if let length = response.value(forHTTPHeaderField: "Content-Length"), Int64(length) != size - start { return nil }
        return size - start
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
            forget(all[index])
        } catch { all[index].failed = error.localizedDescription }
        save()
        startNext()
    }

    /// What's done about one that broke off.
    enum Next: Equatable {
        case again(after: Double)
        /// It goes on once the app is back on the screen, or the system gives it another chance.
        case rests
        case ends
    }

    /// - Parameters:
    ///   - tried: How often it has been tried again without getting any further.
    ///   - isAway: Nobody is looking, so what only has to wait mustn't end as if it had failed.
    nonisolated static func next(tried: Int, isAway: Bool, isTakenAway: Bool, waits: [Double]) -> Next {
        // The system can keep the video hardware from an app that isn't on the screen. Asking for it anew is often enough.
        if isTakenAway { return tried == 0 ? .again(after: 0) : tried < 3 ? .again(after: waits[min(tried, waits.count) - 1]) : isAway ? .rests : .ends }
        return tried < waits.count ? .again(after: waits[tried]) : isAway ? .again(after: waits.last ?? 60) : .ends
    }

    /// The connection broke, or the system was told to stop because the app was closed by hand. It goes on from where it was, by itself.
    /// - Parameter isAlone: It can be the video itself, so the others don't have to wait with it.
    fileprivate func brokeOff(_ id: String, _ reason: String, rest: Data?, isTakenAway: Bool = false, isAlone: Bool = false) {
        let isMoving = moving.remove(id) != nil
        let task = tasks.removeValue(forKey: id)
        paces[id] = nil
        guard let entry = all.first(where: { $0.id == id }), !entry.isComplete else { return startNext() }
        if let rest, let whole = keep(rest, of: entry, task: task) { return finished(id, file: whole) }
        guard !isClosing else { return }
        // The system kept nothing of it, so it begins anew.
        if isOriginal(entry), !isPartlyThere(entry) { received[id] = nil; running[id] = (entry.key, 0) }
        // While a film needs the connection they all wait here, in the order they were in.
        let place = isHeld ? all.map(\.id) : [], own = place.firstIndex(of: id) ?? 0
        if isMoving { waiting.insert(id, at: isHeld ? waiting.firstIndex { (place.firstIndex(of: $0) ?? 0) > own } ?? waiting.count : 0); return startNext(ready: id) }
        let tried = attempts[id] ?? 0
        switch Self.next(tried: tried, isAway: isAway || isAsleep, isTakenAway: isTakenAway, waits: waits) {
        case .ends: end(id, reason, isInterrupted: true)
        case .rests:
            attempts[id] = nil
            if isAlone { aside.insert(id) } else { pause(.away, true) }
            startNext()
        case let .again(wait):
            attempts[id] = tried + 1
            // Nobody takes it away from an app on the screen again and again.
            if isTakenAway, !isAway, tried > 0 { withoutHardware.insert(id) }
            // Woken for this moment only, the app can't wait itself. The system does it instead.
            if entry.size == nil, !entry.fileName.isEmpty, isAsleep { waiting.append(id); return startNext(after: Self.rest) }
            goOn(id, after: wait, reason)
            changed()
        }
    }

    /// The system gave up on one.
    func stopped(_ id: String, _ error: any Error) {
        let rest = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        // What had come in is gone by now if the system gives nothing back.
        guard let entry = all.first(where: { $0.id == id }), Self.isFull(error, free: free, missing: rest == nil ? entry.bytes : entry.bytes - (received[id]?.bytes ?? 0)) else { return brokeOff(id, error.localizedDescription, rest: rest) }
        // Trying again helps nobody until something is deleted, and then someone says so. The system usually keeps nothing of it.
        if let rest, let whole = keep(rest, of: entry, task: tasks[id]) { return finished(id, file: whole) }
        end(id, "There isn't enough space for its \(Format.bytes(entry.bytes)).")
    }

    /// The file was available a moment ago, but the server refused the actual download.
    fileprivate func refused(_ id: String, _ status: Int?) {
        guard let entry = all.first(where: { $0.id == id }) else { return }
        let place = place(of: entry)
        if let place {
            // The system may have written an error page over its copy.
            try? FileManager.default.removeItem(at: place.file)
            if !FileManager.default.fileExists(atPath: part(of: entry).path) { forget(entry) }
        }
        guard let status else { return brokeOff(id, "Something else answered instead of the server.", rest: nil) }
        let reason = "The server returned error \(status)."
        switch status {
        case 401: end(id, "Your sign-in has expired.", isInterrupted: true)
        case 403: end(id, "Your account can't download.")
        case _ where JellyfinError.server(status, "").isPassing: brokeOff(id, reason, rest: nil)
        default:
            // If only the range was refused, try the whole file once.
            guard place != nil else { return end(id, reason) }
            forget(entry)
            brokeOff(id, reason, rest: nil)
        }
    }

    /// Whether there's no room left on the device. The system says so itself, or only that it can't write.
    /// - Parameter free: Only asked when it matters, because the answer can take a second.
    nonisolated static func isFull(_ error: any Error, free: @autoclosure () -> Int64?, missing: Int64) -> Bool {
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue): return true
        case (NSURLErrorDomain, URLError.cannotWriteToFile.rawValue), (NSURLErrorDomain, URLError.cannotCreateFile.rawValue): if let free = free(), free < missing { return true }
        default: break
        }
        return error.underlyingErrors.contains { isFull($0, free: free(), missing: missing) }
    }

    /// How many seconds the system waits before it tries again. A server that starts again takes about as long.
    private static let rest = 60.0

    /// Whether the system only woke the app for a moment.
    private var isAsleep: Bool {
        #if os(iOS)
        runsInBackground && UIApplication.shared.applicationState == .background
        #else
        false
        #endif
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
        /// When they were added. A card that's about these says nothing about any others.
        var batch = Date.distantPast
        /// The server didn't answer, and the system tries again by itself in a minute. The app isn't told when that works.
        var isDelayed = false
        /// None of it came in. Anything less isn't told as a failure.
        var hasFailed: Bool { isOver && failed > 0 && done == 0 }
        enum Wait {
            case app, video, server
            /// The same, but the system asks the server again and again, without the app.
            case answer
        }
    }

    /// Whoever they belong to: the app may have been woken before anyone is signed in.
    private var current: Date { all.compactMap(\.batch).max() ?? .distantPast }

    var overview: Overview? {
        let newest = current
        return overview(of: all.filter { $0.batch == newest }, pace)
    }

    /// Only what this device makes smaller, which the system shows by itself.
    var conversions: Overview? {
        let all = all.filter { $0.size != nil }, batch = converts?.batch ?? all.compactMap(\.batch).max()
        return overview(of: all.filter { $0.batch == batch }, converting.flatMap { paces[$0.id] } ?? Pace())
    }

    /// How far one is, down to the last byte. What's shown in the app moves in bigger steps.
    private func share(of entry: Entry) -> Double {
        guard let share = running[entry.id]?.share else { return 0 }
        return entry.bytes > 0 ? max(share, min(1, Double(received[entry.id]?.bytes ?? 0) / Double(entry.bytes))) : share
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
            done += entry.isComplete ? size : size * share(of: entry)
        }
        let onlyConverts = !rest.isEmpty && rest.allSatisfy { $0.size != nil }
        let waits = rest.isEmpty ? nil : wait(of: rest.filter { !aside.contains($0.id) })
        let isDelayed = !rest.isEmpty && waits == nil && rest.allSatisfy(self.isDelayed), speed = rest.isEmpty || waits != nil || isDelayed ? nil : pace.perSecond(at: .now)
        return Overview(title: Self.name(all.map(\.item)), done: line.count - rest.count, count: all.count, failed: all.count - line.count, share: total > 0 ? done / total : 0,
                        left: sizes.isEmpty ? nil : speed.map { (total - done) / $0 }, isOver: rest.isEmpty, isVideo: all.allSatisfy { $0.item.isVideo },
                        onlyConverts: onlyConverts, waits: waits, bytes: sizes.count == line.count ? sizes.reduce(0, +) : 0, isAbout: rest.contains { $0.size != nil }, speed: speed,
                        item: all.first { !$0.fileName.isEmpty }?.item, batch: all[0].batch ?? .distantPast, isDelayed: isDelayed)
    }

    private func isDelayed(_ entry: Entry) -> Bool { entry.failed != nil || questions[entry.id] != nil || tasks[entry.id]?.earliestBeginDate.map { $0 > .now } == true }

    /// What has to happen before any of these goes on.
    private func wait(of line: [Entry]) -> Overview.Wait? {
        // All that's left was set aside, which is only tried again on the screen.
        if line.isEmpty { return .app }
        if line.allSatisfy({ $0.failed != nil }) { return .server }
        if line.allSatisfy({ $0.failed != nil || questions[$0.id] != nil }) { return .answer }
        return line.contains { $0.size == nil } || pauses.isEmpty ? nil : pauses.contains(.away) ? .app : .video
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
            let id = task.taskDescription ?? "", status = JellyfinClient.status(of: task.response)
            if id.hasPrefix(Downloads.question) {
                // A server that knows nothing of parts would send all of it.
                guard status == 200, total < 0 || total > 1000 else { return }
                MainActor.assumeIsolated { owner?.answered(String(id.dropFirst(Downloads.question.count)), task, status) }
                return task.cancel()
            }
            // The page that comes with an error isn't part of the file.
            guard status == 200 || status == 206 else { return }
            MainActor.assumeIsolated { owner?.received(id, done, of: total) }
        }

        nonisolated func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let id = task.taskDescription ?? "", status = JellyfinClient.status(of: task.response)
            if id.hasPrefix(Downloads.question) {
                return MainActor.assumeIsolated { owner?.answered(String(id.dropFirst(Downloads.question.count)), task, status) }
            }
            // The system deletes the file when this returns, so the move has to happen now.
            MainActor.assumeIsolated {
                if status == 206, !Downloads.hasLastPart(task.response, file: location) {
                    // The same reply on every wake would download these bytes over and over.
                    owner?.end(id, "The server sent only part of the file.")
                    return
                }
                if status == 200 || status == 206 { owner?.finished(id, file: location) }
                else { owner?.refused(id, status) }
            }
        }

        #if os(iOS)
        nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
            MainActor.assumeIsolated { owner?.settle() }
        }
        #endif

        nonisolated func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            if let id = task.taskDescription, id.hasPrefix(Downloads.question) {
                guard (error as? URLError)?.code != .cancelled else { return }
                return MainActor.assumeIsolated { owner?.answered(String(id.dropFirst(Downloads.question.count)), task, nil) }
            }
            let id = task.taskDescription ?? ""
            MainActor.assumeIsolated { owner?.stopped(id, error) }
        }
    }
}

#if os(iOS)
/// A little time to finish something after the app was left. The system closes an app that doesn't give it back before it's over,
/// and with it everything else that was still going on.
@MainActor
private final class DownloadBackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() { id = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
}
#endif
