import Foundation
import Observation

/// Watching together: keeps playback in step with everyone else in a group.
@MainActor @Observable
final class SyncPlay {
    private(set) var groupName: String?
    private(set) var participants: [String] = []
    /// The groups that can be joined, as of the last time someone looked.
    private(set) var groups: [SyncGroup] = []
    private(set) var isWaiting = false
    /// Closed the video but stayed in the group, which carries on without this device.
    private(set) var isAway = false
    var isActive: Bool { groupName != nil }
    /// There's something on that this device can come back to.
    var canRejoin: Bool { isAway && lastQueue != nil }
    /// There's something on that this device takes part in.
    var canGoBack: Bool { !isAway && lastQueue != nil }

    @ObservationIgnored weak var manager: PlaybackManager?
    @ObservationIgnored var client: JellyfinClient? { didSet { if oldValue !== client { reset(); groups = [] } } }
    @ObservationIgnored private var playlist: [String] = []
    @ObservationIgnored private var offset = 0.0
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var requested: (place: Double, step: Double?, at: TimeInterval)?
    var pendingSeek: Double? {
        guard let requested, Reserve.now - requested.at < 3 else { return nil }
        return requested.place
    }
    @ObservationIgnored private var bufferTask: Task<Void, Never>?
    @ObservationIgnored private var lastCommand: Command?
    private var lastQueue: QueueInfo?
    @ObservationIgnored private var lastQueueUpdate = Date.distantPast
    /// How often the group was told to open something.
    @ObservationIgnored private var opened = 0
    @ObservationIgnored private var waitingForReady = false
    /// Until when the group can be expected to go on without anyone here doing anything. That has an end because the server doesn't always
    /// say when a wait is over, for one when the last person who was still loading leaves a paused film.
    @ObservationIgnored private var goesOnUntil = Date.distantPast
    @ObservationIgnored var patience = 300.0
    var goesOn: Bool { goesOnUntil > .now }

    private struct Command: Decodable, Equatable {
        var playlistItemId: String?
        var when: String?
        var positionTicks: Int64?
        var command: String
        var emittedAt: String?
    }
    private struct Update<T: Decodable>: Decodable { var type: String?; var data: T? }
    private struct Kind: Decodable { var type: String? }
    private struct GroupInfo: Decodable { var groupName: String?; var participants: [String]?; var state: String? }
    private struct StateInfo: Decodable { var state: String? }
    private struct QueueInfo: Decodable {
        struct Entry: Decodable { var itemId: String; var playlistItemId: String }
        var reason: String?
        var lastUpdate: String?
        var playlist: [Entry]
        var playingItemIndex: Int
        var startPositionTicks: Int64?
        var isPlaying: Bool?
    }
    private struct Clock: Decodable { var requestReceptionTime: String; var responseTransmissionTime: String }

    private var currentEntry: String? { manager.flatMap { playlist[safe: $0.index] } }

    // MARK: Joining and leaving

    func lookUp() async {
        let client = client, found = (try? await client?.syncGroups()) ?? []
        if self.client === client { groups = found }
    }

    func create(name: String) async throws { try await client?.syncPlay("New", ["groupName": name]) }
    func join(_ group: SyncGroup) async throws { try await client?.syncPlay("Join", ["groupId": group.id]) }
    func leave() {
        let client = client
        Task { try? await client?.syncPlay("Leave") }
        reset()
    }

    /// The video was closed here. Without this the server would hold everyone else up waiting for this device.
    func stepAway() {
        guard isActive, !isAway else { return }
        isAway = true
        clearSeek()
        waitingForReady = false
        commandTask?.cancel()
        send("SetIgnoreWait", ["ignoreWait": true])
    }

    /// Goes back to what the group is watching, at the point they're at.
    func rejoin() {
        guard canRejoin else { return }
        isAway = false
        Task {
            try? await client?.syncPlay("SetIgnoreWait", ["ignoreWait": false])
            await goBack()
        }
    }

    /// Opens what the group is watching once more.
    func goBack() async {
        guard !isAway, let info = lastQueue else { return }
        var position = Double(info.startPositionTicks ?? 0) / ticksPerSecond
        if let command = lastCommand, command.playlistItemId == info.playlist[safe: info.playingItemIndex]?.playlistItemId { position = place(of: command) }
        await load(info, at: position)
        for _ in 0 ..< 200 {
            guard !Task.isCancelled, !isAway else { return }
            if manager?.isPreparing != true && manager?.isBuffering != true { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Whatever the server said meanwhile found nothing here to play. It can also be on to something else by now.
        guard !Task.isCancelled, !isAway, let manager, manager.error == nil, let command = lastCommand, let entry = currentEntry, command.playlistItemId == entry else { return }
        // A command received while away has no timer, and its turn may still be ahead.
        if let when = command.when.flatMap(parseDate), when > Date().addingTimeInterval(offset) {
            return schedule(command, on: manager)
        }
        let now = place(of: command)
        if abs(manager.position - now) > 0.3 { manager.applySeek(now) }
        if command.command == "Unpause" { manager.applyPlay() }
    }

    /// Where the group is now, going by the last thing the server said.
    private func place(of command: Command) -> Double {
        let start = Double(command.positionTicks ?? 0) / ticksPerSecond
        guard command.command == "Unpause", let when = command.when.flatMap(parseDate) else { return start }
        return start + max(0, Date().addingTimeInterval(offset).timeIntervalSince(when))
    }

    private func reset() {
        clearSeek()
        groupName = nil
        participants = []
        playlist = []
        isWaiting = false
        goesOnUntil = .distantPast
        isAway = false
        waitingForReady = false
        lastQueue = nil
        lastCommand = nil
        lastQueueUpdate = .distantPast
        clockTask?.cancel()
        commandTask?.cancel()
        bufferTask?.cancel()
    }

    // MARK: Messages from the server

    func handle(_ message: ServerSocket.Message) {
        if message.type == "SyncPlayCommand", let command = try? JSONDecoder.jellyfin.decode(Command.self, from: message.data) { return apply(command) }
        guard message.type == "SyncPlayGroupUpdate", let kind = try? JSONDecoder.jellyfin.decode(Kind.self, from: message.data).type else { return }
        func payload<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder.jellyfin.decode(Update<T>.self, from: message.data).data }
        switch kind {
        case "GroupJoined":
            guard let info = payload(GroupInfo.self) else { return }
            groupName = info.groupName ?? "Group"
            participants = info.participants ?? []
            startClock()
            watchBuffering()
            // Whoever starts a group brings along what they're already watching.
            if let manager, manager.isVideo, participants.count <= 1 {
                let ids = manager.queue.map(\.item.id), index = manager.index, position = manager.position
                Task { await setQueue(ids, at: index, position: position) }
            }
        case "UserJoined":
            // Everyone else is paused until the newcomer has opened the film as well, and that isn't called a wait either.
            if manager?.isPaused == false { goesOnUntil = .now + patience }
            if let name = payload(String.self), !participants.contains(name) { participants.append(name); manager?.message = "\(name) joined" }
        case "UserLeft": if let name = payload(String.self) { participants.removeAll { $0 == name }; manager?.message = "\(name) left" }
        case "GroupLeft", "NotInGroup", "GroupDoesNotExist": reset()
        case "LibraryAccessDenied":
            manager?.message = "You don't have access to what this group is watching."
            reset()
        case "StateUpdate":
            let state = payload(StateInfo.self)?.state
            switch state {
            // However often it's said, a wait counts from its start.
            case "Waiting": if !isWaiting { goesOnUntil = .now + patience }
            // The command to play that comes with it only takes effect a little later.
            case "Playing": goesOnUntil = min(goesOnUntil, .now + 5)
            default: goesOnUntil = .distantPast
            }
            isWaiting = state == "Waiting"
        case "PlayQueue": if let info = payload(QueueInfo.self) { Task { await apply(info) } }
        default: break
        }
    }

    private func apply(_ info: QueueInfo) async {
        guard let manager, let client, isActive else { return }
        // Updates can arrive out of order.
        if let stamp = info.lastUpdate.flatMap(parseDate) {
            guard stamp >= lastQueueUpdate else { return }
            lastQueueUpdate = stamp
        }
        let previous = currentEntry
        lastQueue = info.playlist.isEmpty ? nil : info
        playlist = info.playlist.map(\.playlistItemId)
        guard info.playlist.indices.contains(info.playingItemIndex) else { return }
        // Someone picked something new, so everyone's in again.
        let comesBack = isAway
        if comesBack {
            guard info.reason == "NewPlaylist" else { return }
            isAway = false
        }
        let start = Double(info.startPositionTicks ?? 0) / ticksPerSecond
        let starts = ["NewPlaylist", "SetCurrentItem", "NextItem", "PreviousItem"].contains(info.reason ?? "NewPlaylist")
        if starts { opened += 1 }
        if comesBack { try? await client.syncPlay("SetIgnoreWait", ["ignoreWait": false]) }
        if starts || previous != playlist[info.playingItemIndex] {
            clearSeek()
            waitingForReady = true
            // The server waits for everyone to open this, but only says so once it's over.
            goesOnUntil = .now + patience
            await load(info, at: start)
            await sendReady(at: start)
        } else {
            manager.updateQueue(await items(info), at: info.playingItemIndex)
        }
    }

    private func load(_ info: QueueInfo, at start: Double) async {
        await manager?.replaceQueue(await items(info), at: info.playingItemIndex, position: start, paused: true)
    }

    private func items(_ info: QueueInfo) async -> [Item] {
        guard let manager, let client else { return [] }
        let ids = info.playlist.map(\.itemId)
        var known = Dictionary(manager.queue.map { ($0.item.id, $0.item) }) { first, _ in first }
        let missing = Array(Set(ids.filter { known[$0] == nil }))
        for start in stride(from: 0, to: missing.count, by: 80) {
            let chunk = missing[start ..< min(start + 80, missing.count)].joined(separator: ",")
            for item in (try? await client.items(["ids": chunk]))?.items ?? [] { known[item.id] = item }
        }
        return ids.map { known[$0] ?? Item(id: $0) }
    }

    private func apply(_ command: Command) {
        guard isActive, command != lastCommand, let manager else { return }
        lastCommand = command
        guard !isAway else { return }
        if let id = command.playlistItemId, command.command != "Stop", id != currentEntry { return }
        schedule(command, on: manager)
    }

    private func schedule(_ command: Command, on manager: PlaybackManager) {
        let when = command.when.flatMap(parseDate) ?? Date()
        let delay = when.timeIntervalSince(Date().addingTimeInterval(offset))
        let target = Double(command.positionTicks ?? 0) / ticksPerSecond
        commandTask?.cancel()
        commandTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, command.command == "Stop" || command.playlistItemId == nil || command.playlistItemId == currentEntry else { return }
            waitingForReady = false
            switch command.command {
            case "Unpause":
                // Arriving late means the others are already ahead.
                let expected = target + max(0, -delay)
                if abs(manager.position - expected) > 0.4 { manager.applySeek(expected) }
                manager.applyPlay()
            case "Pause":
                manager.applyPause()
                if abs(manager.position - target) > 0.1 { manager.applySeek(target) }
            case "Seek":
                manager.applyPause()
                // An answer to an earlier press can arrive after the next one has been sent.
                let arrived = pendingSeek.map { abs($0 - target) < 0.01 } == true
                let step = arrived ? requested?.step : nil
                if arrived { requested = nil }
                manager.applySeek(target, step: step)
                if pendingSeek != nil { manager.prepareGroupSeek() }
                waitingForReady = true
                await sendReady(at: target)
            case "Stop": manager.stop()
            default: break
            }
        }
    }

    // MARK: Requests

    /// Whether the group plays it. The server doesn't say when it doesn't, as when somebody in the group isn't allowed to see it.
    @discardableResult
    func setQueue(_ ids: [String], at index: Int, position: Double) async -> Bool {
        struct Body: Encodable { let playingQueue: [String]; let playingItemPosition: Int; let startPositionTicks: Int64 }
        let before = opened
        do { try await client?.syncPlay("SetNewQueue", Body(playingQueue: ids, playingItemPosition: index, startPositionTicks: Int64(position * ticksPerSecond))) } catch { return opened != before }
        for _ in 0 ..< 50 {
            guard opened == before, isActive, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return opened != before
    }

    private func send(_ action: String, _ body: (any Encodable & Sendable)? = nil) {
        let client = client
        Task { try? await client?.syncPlay(action, body) }
    }

    func requestPlay() { send("Unpause") }
    func requestPause() { send("Pause") }
    /// Send the latest place after the previous request finishes. Two requests in flight can reach the group in reverse order.
    func requestSeek(_ time: Double, step: Double? = nil) {
        guard let client, isActive, !isAway else { return }
        requested = (time, step, Reserve.now)
        manager?.prepareGroupSeek()
        guard seekTask == nil else { return }
        seekTask = Task {
            while !Task.isCancelled, let next = pendingSeek {
                try? await client.syncPlay("Seek", ["positionTicks": Int64(next * ticksPerSecond)])
                if next == pendingSeek { break }
            }
            if !Task.isCancelled { seekTask = nil }
        }
    }

    private func clearSeek() {
        seekTask?.cancel()
        seekTask = nil
        requested = nil
    }
    func requestNext(automatic: Bool = false) {
        // After the last one the server has nothing more to say.
        if automatic { goesOnUntil = manager?.nextEntry == nil ? .distantPast : .now + patience }
        if let id = currentEntry { send("NextItem", ["playlistItemId": id]) }
    }
    func requestPrevious() { if let id = currentEntry { send("PreviousItem", ["playlistItemId": id]) } }

    private struct StateBody: Encodable, Sendable { let when: String; let positionTicks: Int64; let isPlaying: Bool; let playlistItemId: String }

    private func stateBody(playing: Bool) -> StateBody? {
        guard let manager, let id = currentEntry else { return nil }
        return StateBody(when: isoString(Date().addingTimeInterval(offset)), positionTicks: Int64(manager.position * ticksPerSecond), isPlaying: playing, playlistItemId: id)
    }

    /// Tells the group this device has the video loaded. The server starts everyone once all are ready.
    ///
    /// It has to wait until the video is really at `target`: the server answers a "ready" from anywhere else
    /// with another seek, and the two would go back and forth many times a second.
    private func sendReady(at target: Double) async {
        for attempt in 0 ..< 300 {
            guard isActive, let manager, !Task.isCancelled else { return }
            let arrived = abs(manager.position - target) < 0.3 || attempt > 100
            if !manager.isPreparing, !manager.isBuffering, arrived { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled else { return }
        waitingForReady = false
        if let body = stateBody(playing: false) { try? await client?.syncPlay("Ready", body) }
    }

    private func watchBuffering() {
        bufferTask?.cancel()
        bufferTask = Task {
            var reported = false, since: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let manager, manager.isVideo, !waitingForReady, !isAway else { since = nil; continue }
                if manager.isBuffering {
                    let start = since ?? Date()
                    since = start
                    if !reported, Date().timeIntervalSince(start) > 1.5, let body = stateBody(playing: true) { reported = true; send("Buffering", body) }
                } else {
                    since = nil
                    if reported, let body = stateBody(playing: true) { reported = false; send("Ready", body) }
                }
            }
        }
    }

    /// Measures how far this device's clock is from the server's.
    private func startClock() {
        clockTask?.cancel()
        clockTask = Task {
            var samples: [(delay: Double, offset: Double)] = []
            var count = 0
            while !Task.isCancelled {
                let sent = Date()
                if let clock: Clock = try? await client?.get("/GetUtcTime"), let received = parseDate(clock.requestReceptionTime), let replied = parseDate(clock.responseTransmissionTime) {
                    let back = Date()
                    let roundTrip = back.timeIntervalSince(sent) - replied.timeIntervalSince(received)
                    samples.append((roundTrip, (received.timeIntervalSince(sent) + replied.timeIntervalSince(back)) / 2))
                    samples = samples.suffix(8)
                    let best = samples.min { $0.delay < $1.delay }!
                    offset = best.offset
                    send("Ping", ["ping": Int(best.delay * 500)])
                }
                count += 1
                try? await Task.sleep(for: .seconds(count < 4 ? 1 : 30))
            }
        }
    }
}
