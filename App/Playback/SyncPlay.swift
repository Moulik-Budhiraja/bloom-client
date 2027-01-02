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
    var isShared: Bool { isActive && !isAway && lastQueue != nil }
    private(set) var isStarting = false
    /// There's something on that this device can come back to.
    var canRejoin: Bool { isAway && lastQueue != nil }

    @ObservationIgnored weak var manager: PlaybackManager?
    @ObservationIgnored var client: JellyfinClient? {
        didSet {
            guard oldValue !== client else { return }
            defer { leftGroupID = nil }
            // An unanswered queue change must fall back to local playback without being sent twice.
            guard isShared, !awaitsQueue, let client, let token = client.token, !token.isEmpty,
                  oldValue?.token == token, oldValue?.userID == client.userID else {
                reset()
                groups = []
                return
            }
            // A different address for the same account still belongs to this group.
            // Ignore failures from the old connection while the new socket reconnects.
            turn += 1
            cancelReconnect()
            clearSeek()
            if pending == nil { isStarting = false }
        }
    }
    @ObservationIgnored private var groupID: String?
    @ObservationIgnored private var leftGroupID: String?
    @ObservationIgnored private var returning = false
    @ObservationIgnored private var joining = false
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var awaitingSnapshot = false
    var canGoBack: Bool { isShared }
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var requested: (place: Double, step: Double?, at: TimeInterval)?
    var pendingSeek: Double? {
        guard let requested, Reserve.now - requested.at < 3 else { return nil }
        return requested.place
    }
    /// Something was picked for the group, and the group hasn't been given it yet.
    @ObservationIgnored private var pendingQueue: UUID?
    var awaitsQueue: Bool { pendingQueue != nil }
    /// How long that may take.
    @ObservationIgnored var queuePatience = 10.0
    @ObservationIgnored private var clock = GroupClock()
    @ObservationIgnored private var queueTask: Task<Void, Never>?
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var pending: Command?
    @ObservationIgnored private var playing: (when: Date, position: Double)?
    @ObservationIgnored private var ready: (target: Double, since: Double)?
    @ObservationIgnored private var stalled: Double?
    @ObservationIgnored private var buffering: Task<Void, Never>?
    @ObservationIgnored private var jumped = -Double.infinity
    @ObservationIgnored private var drift = GroupClock.Drift()
    @ObservationIgnored private var macDrift = GroupClock.MacDrift()
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var bufferTask: Task<Void, Never>?
    @ObservationIgnored private var lastCommand: Command?
    private var lastQueue: QueueInfo?
    @ObservationIgnored private var lastQueueUpdate = Date.distantPast
    @ObservationIgnored private var entrySince = Date.distantPast
    /// Until when the group can be expected to go on without anyone here doing anything. That has an end because the server doesn't always
    /// say when a wait is over, for one when the last person who was still loading leaves a paused film.
    @ObservationIgnored private var goesOnUntil = Date.distantPast
    @ObservationIgnored var patience = 300.0
    var goesOn: Bool { goesOnUntil > .now }

    private struct Command: Decodable, Equatable {
        var groupId: String?
        var playlistItemId: String?
        var when: String?
        var positionTicks: Int64?
        var command: String
        var emittedAt: String?
    }
    private struct Update<T: Decodable>: Decodable { var type: String?; var data: T? }
    private struct Kind: Decodable { var type: String?; var groupId: String? }
    private struct GroupInfo: Decodable { var groupId: String?; var groupName: String?; var participants: [String]?; var state: String? }
    private struct StateInfo: Decodable { var state: String? }
    private struct QueueInfo: Decodable {
        struct Entry: Decodable, Equatable { var itemId: String; var playlistItemId: String }
        var reason: String?
        var lastUpdate: String?
        var playlist: [Entry]
        var playingItemIndex: Int
        var startPositionTicks: Int64?
        var repeatMode: String?
        var shuffleMode: String?
    }
    private struct Clock: Decodable { var requestReceptionTime: String; var responseTransmissionTime: String }

    private var currentEntry: String? { lastQueue.flatMap { $0.playlist[safe: $0.playingItemIndex]?.playlistItemId } }

    // MARK: Joining and leaving

    func lookUp() async {
        let client = client, found = (try? await client?.syncGroups()) ?? []
        if self.client === client { groups = found }
    }

    func create(name: String) async throws { try await client?.syncPlay("New", ["groupName": name]) }
    func join(_ group: SyncGroup) async throws {
        if leftGroupID == group.id { leftGroupID = nil }
        try await client?.syncPlay("Join", ["groupId": group.id])
    }
    func leave() {
        disconnect()
        manager?.cancelGroupSelection()
    }

    private func disconnect() {
        let client = client
        Task { try? await client?.syncPlay("Leave") }
        reset(leaving: true)
    }

    /// The video was closed here. Without this the server would hold everyone else up waiting for this device.
    func stepAway() {
        guard isActive, !isAway else { return }
        isAway = true
        cancelReconnect()
        clearSeek()
        queueTask?.cancel()
        opening = false
        cancelCommand()
        manager?.groupRate(nil)
        send("SetIgnoreWait", ["ignoreWait": true])
    }

    func rejoin() {
        guard canRejoin, let info = lastQueue else { return }
        isAway = false
        returnToQueue(info, comingBack: true)
    }

    func goBack() async {
        guard isShared, let info = lastQueue else { return }
        returnToQueue(info, comingBack: false)
        await queueTask?.value
    }

    private func returnToQueue(_ info: QueueInfo, comingBack: Bool) {
        let start = lastCommand.flatMap { $0.playlistItemId == currentEntry ? place(of: $0) : nil }
        open(info, at: start ?? Double(info.startPositionTicks ?? 0) / ticksPerSecond, comingBack: comingBack)
        if let lastCommand, lastCommand.command == "Unpause", lastCommand.playlistItemId == currentEntry { pending = lastCommand }
    }

    /// A dropped socket can remove this device from the group. Ask for the latest
    /// position first, so reconnecting a surviving session doesn't pause everyone.
    func reconnect() {
        guard isActive, let id = groupID else { return }
        if isAway { return disconnect() }
        cancelReconnect()
        startClock()
        returning = true
        if !opening, !isWaiting, let manager, !manager.isBuffering, !manager.airPlay.isSeeking, currentEntry != nil {
            let mine = turn
            reconnectTask = Task { [client] in
                // A local pause advances the turn before the player reports it.
                // Still reconnect, with the current position and the new intent.
                guard !Task.isCancelled, returning, !joining, groupID == id, self.client === client,
                      let body = stateBody(playing: mine == turn && !manager.isPaused) else { return }
                try? await client?.syncPlay("Ready", body)
            }
        } else {
            requestJoin(id)
        }
    }

    private func requestJoin(_ id: String) {
        reconnectTask?.cancel()
        joining = true
        reconnectTask = Task { [client] in
            guard !Task.isCancelled, returning, joining, groupID == id, self.client === client else { return }
            do { try await client?.syncPlay("Join", ["groupId": id]) }
            catch {
                guard !Task.isCancelled, returning, joining, groupID == id, self.client === client else { return }
                manager?.message = "Lost contact with the group."
                disconnect()
            }
        }
    }

    private func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        returning = false
        joining = false
    }

    /// Where the group is now, going by the last thing the server said.
    private func place(of command: Command) -> Double {
        let start = Double(command.positionTicks ?? 0) / ticksPerSecond
        guard command.command == "Unpause", let when = command.when.flatMap(parseDate) else { return start }
        return start + max(0, clock.now().timeIntervalSince(when))
    }

    private func reset(leaving: Bool = false) {
        // Losing membership after Back also ends the option to return in place.
        if leaving || isAway, let groupID { leftGroupID = groupID }
        groupName = nil
        participants = []
        groupID = nil
        pendingQueue = nil
        clearSeek()
        cancelReconnect()
        awaitingSnapshot = false
        queueTask?.cancel()
        opening = false
        cancelCommand()
        manager?.groupRate(nil)
        clock = GroupClock()
        isWaiting = false
        goesOnUntil = .distantPast
        isAway = false
        lastQueue = nil
        lastCommand = nil
        lastQueueUpdate = .distantPast
        entrySince = .distantPast
        clockTask?.cancel()
        bufferTask?.cancel()
    }

    // MARK: Messages from the server

    func handle(_ message: ServerSocket.Message) {
        if message.type == "SyncPlayCommand", let command = try? JSONDecoder.jellyfin.decode(Command.self, from: message.data) { return apply(command) }
        guard message.type == "SyncPlayGroupUpdate", let update = try? JSONDecoder.jellyfin.decode(Kind.self, from: message.data), let kind = update.type else { return }
        if let id = update.groupId, let groupID, id != groupID, ["PlayQueue", "StateUpdate", "UserJoined", "UserLeft", "GroupLeft"].contains(kind) { return }
        func payload<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder.jellyfin.decode(Update<T>.self, from: message.data).data }
        switch kind {
        case "GroupJoined":
            guard let info = payload(GroupInfo.self) else { return }
            let id = info.groupId ?? update.groupId
            // An earlier Join can still be acknowledged after Leave.
            if let id, id == leftGroupID { return }
            if isActive, groupID != id { reset() }
            groupID = id
            returning = false
            // A Join can reach Jellyfin just before the viewer closes the player.
            // The first queue describes the group, even when labelled NewPlaylist.
            awaitingSnapshot = true
            if isAway { send("SetIgnoreWait", ["ignoreWait": true]) }
            groupName = info.groupName ?? "Group"
            participants = info.participants ?? []
            startClock()
            watchBuffering()
            // Whoever starts a group brings along what they're already watching.
            if !isAway, let manager, manager.isVideo, lastQueue == nil, participants.count <= 1 {
                let ids = manager.queue.map(\.item.id), index = manager.index, position = manager.reachedPlace
                Task {
                    guard groupID == id, !isAway, lastQueue == nil, !awaitsQueue else { return }
                    let request = UUID()
                    try await setQueue(ids, at: index, position: position, request: request)
                    _ = try await waitForQueue(request)
                }
            }
        case "UserJoined":
            // Everyone else is paused until the newcomer has opened the film as well, and that isn't called a wait either.
            if manager?.isPaused == false { goesOnUntil = .now + patience }
            if let name = payload(String.self), !participants.contains(name) { participants.append(name); manager?.message = "\(name) joined" }
        case "UserLeft": if let name = payload(String.self) { participants.removeAll { $0 == name }; manager?.message = "\(name) left" }
        case "NotInGroup" where returning:
            if !joining, let groupID { requestJoin(groupID) }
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
        case "PlayQueue": if let info = payload(QueueInfo.self) { apply(info) }
        default: break
        }
    }

    private func apply(_ info: QueueInfo) {
        guard let manager, isActive else { return }
        // The first playlist can arrive after the selection timed out.
        // Closing the player cancels the pick, even if the request is still in flight.
        let snapshot = awaitingSnapshot && !manager.pickedForGroup
        awaitingSnapshot = false
        if let stamp = info.lastUpdate.flatMap(parseDate) {
            guard stamp >= lastQueueUpdate else { return }
            lastQueueUpdate = stamp
        }
        returning = false
        let previous = lastQueue.flatMap { $0.playlist[safe: $0.playingItemIndex] }
        guard info.playlist.indices.contains(info.playingItemIndex) else {
            if isShared { manager.stop() }
            lastQueue = nil
            lastCommand = nil
            return
        }
        // Publish the new entry before fetching its details. Its first command can arrive immediately.
        lastQueue = info
        manager.groupOrder(repeatMode: info.repeatMode, shuffle: info.shuffleMode)
        let fresh = (info.reason ?? "NewPlaylist") == "NewPlaylist"
        if fresh { pendingQueue = nil }
        let changesItem = fresh || previous != info.playlist[info.playingItemIndex] || ["SetCurrentItem", "NextItem", "PreviousItem"].contains(info.reason ?? "")
        if changesItem {
            lastCommand = nil
            entrySince = info.lastUpdate.flatMap(parseDate) ?? .distantPast
        }
        guard !isAway || (fresh && !snapshot) else { return }
        let comingBack = isAway
        isAway = false
        if changesItem {
            open(info, at: Double(info.startPositionTicks ?? 0) / ticksPerSecond, comingBack: comingBack)
        } else if !opening {
            queueTask?.cancel()
            updateQueue(info)
        }
    }

    private func updateQueue(_ info: QueueInfo) {
        queueTask = Task {
            let list = await items(info)
            guard !Task.isCancelled, isShared else { return }
            manager?.updateQueue(list, at: info.playingItemIndex)
        }
    }

    private func open(_ info: QueueInfo, at start: Double, comingBack: Bool) {
        queueTask?.cancel()
        clearSeek()
        cancelCommand()
        opening = true
        goesOnUntil = .now + patience
        manager?.groupRate(1)
        queueTask = Task {
            if comingBack { try? await client?.syncPlay("SetIgnoreWait", ["ignoreWait": false]) }
            let list = await items(info)
            guard !Task.isCancelled, isShared else { return }
            await manager?.replaceQueue(list, at: info.playingItemIndex, position: start, paused: true)
            guard !Task.isCancelled, isShared else { return }
            opening = false
            // Edits to the rest of the queue must not restart this film or cancel its first command.
            if let latest = lastQueue, latest.playlist != info.playlist || latest.playingItemIndex != info.playingItemIndex {
                updateQueue(latest)
            }
            // Replaying the command after a failed retry mustn't start another retry.
            if manager?.error != nil { pending = nil; return }
            if pending == nil { ready = (start, GroupClock.uptime) }
            check()
        }
    }

    private func items(_ info: QueueInfo) async -> [Item] {
        guard let manager, let client else { return [] }
        let ids = info.playlist.map { UUID(uuidString: $0.itemId) == nil ? $0.itemId : $0.itemId.replacingOccurrences(of: "-", with: "") }
        var known = Dictionary(manager.queue.map { ($0.item.id, $0.item) }) { first, _ in first }
        let missing = Array(Set(ids.filter { known[$0] == nil }))
        for start in stride(from: 0, to: missing.count, by: 80) {
            if Task.isCancelled { return [] }
            let chunk = missing[start ..< min(start + 80, missing.count)].joined(separator: ",")
            for item in (try? await client.items(["ids": chunk]))?.items ?? [] { known[item.id] = item }
        }
        return ids.map { known[$0] ?? Item(id: $0) }
    }

    private func cancelCommand() {
        turn += 1
        drift = GroupClock.Drift()
        macDrift = GroupClock.MacDrift()
        commandTask?.cancel()
        commandTask = nil
        pending = nil
        playing = nil
        ready = nil
        isStarting = false
        stalled = nil
        buffering = nil
        if isShared { manager?.groupRate(1) }
    }

    private func apply(_ received: Command) {
        var command = received
        guard isActive, ["Unpause", "Pause", "Seek", "Stop"].contains(command.command) else { return }
        if let id = command.groupId, groupID != id { return }
        let emitted = command.emittedAt.flatMap(parseDate)
        if let emitted, emitted < entrySince { return }
        if command.command != "Stop" {
            guard let currentEntry, command.playlistItemId == nil || command.playlistItemId == currentEntry else { return }
            // Remember which video an untagged command was for, even while away.
            command.playlistItemId = currentEntry
        }
        guard command != lastCommand else { return }
        if let emitted {
            if let previous = lastCommand?.emittedAt.flatMap(parseDate), emitted < previous { return }
            clock.observe(emitted)
        }
        returning = false
        lastCommand = command
        guard isShared else { return }
        cancelCommand()
        // Without a deadline, an old "play" can refer to the item that is being replaced.
        if opening, command.command == "Unpause", command.when == nil { manager?.groupWillPlay(); return }
        pending = command
        schedule()
    }

    private func schedule() {
        guard let command = pending, let manager, isShared else { return }
        commandTask?.cancel()
        commandTask = nil
        if command.command != "Stop", opening || manager.isPreparing { return }
        let when = command.when.flatMap(parseDate)
        if let when, when.timeIntervalSince(clock.now()) > 0.001 {
            let delay = min(1, when.timeIntervalSince(clock.now()))
            isStarting = command.command == "Unpause"
            commandTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.schedule()
            }
            return
        }
        pending = nil
        isStarting = false
        let target = place(of: command), distance = abs(manager.syncPosition - target)
        switch command.command {
        case "Unpause":
            if let when { playing = (when, Double(command.positionTicks ?? 0) / ticksPerSecond) }
            if !manager.isLive, distance > 0.12 { jump(to: target) }
            manager.applyPlay()
        case "Pause", "Seek":
            manager.applyPause()
            let seek = command.command == "Seek"
            if seek {
                let arrived = pendingSeek.map { abs($0 - target) < 0.01 } == true
                let step = arrived ? requested?.step : nil
                if arrived { requested = nil }
                if !manager.isLive { manager.applySeek(target, step: step) }
                if pendingSeek != nil { manager.prepareGroupSeek() }
            } else if !manager.isLive, distance > 0.025 { manager.applySeek(target) }
            if seek { ready = (target, GroupClock.uptime); check() }
        case "Stop": manager.stop()
        default: break
        }
    }

    // MARK: Requests

    func setQueue(_ ids: [String], at index: Int, position: Double, request: UUID = UUID()) async throws {
        struct Body: Encodable { let playingQueue: [String]; let playingItemPosition: Int; let startPositionTicks: Int64 }
        guard isActive, ids.indices.contains(index) else { return }
        // Jellyfin checks every title for every member, so keep the selected title and its neighbors.
        let start = max(0, index - 50)
        let list = Array(ids[start ..< min(index + 251, ids.count)])
        pendingQueue = request
        do {
            try await client?.syncPlay("SetNewQueue", Body(playingQueue: list, playingItemPosition: index - start, startPositionTicks: Int64(position * ticksPerSecond)))
        } catch {
            endQueueRequest(request)
            throw error
        }
    }

    /// Jellyfin can accept the request without sending a playlist if a member can't play it.
    func waitForQueue(_ request: UUID) async throws -> Bool {
        defer { endQueueRequest(request) }
        let end = Date() + queuePatience
        while pendingQueue == request, Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        return pendingQueue != request
    }

    func endQueueRequest(_ request: UUID) {
        if pendingQueue == request { pendingQueue = nil }
    }

    private func send(_ action: String, _ body: (any Encodable & Sendable)? = nil) {
        let client = client
        Task { try? await client?.syncPlay(action, body) }
    }

    func requestPlay() {
        isStarting = true
        control("Unpause")
    }

    func requestPause() {
        cancelCommand()
        manager?.applyPause()
        control("Pause")
    }

    /// Send the latest place after the previous request finishes. Two requests in flight can reach the group in reverse order.
    func requestSeek(_ time: Double, step: Double? = nil) {
        guard let client, isActive, !isAway else { return }
        requested = (time, step, Reserve.now)
        manager?.prepareGroupSeek()
        guard seekTask == nil else { return }
        seekTask = Task {
            while !Task.isCancelled, let target = requested?.place {
                do { try await client.syncPlay("Seek", ["positionTicks": Int64(target * ticksPerSecond)]) }
                catch {
                    if !Task.isCancelled, target == requested?.place {
                        manager?.message = "Lost contact with the group."
                        disconnect()
                        return
                    }
                }
                if target == requested?.place { break }
            }
            if !Task.isCancelled { seekTask = nil }
        }
    }

    private func clearSeek() {
        seekTask?.cancel()
        seekTask = nil
        requested = nil
    }

    private func control(_ action: String, _ body: (any Encodable & Sendable)? = nil) {
        let mine = turn, client = client
        Task {
            // A stale Ready describes the wrong frame. An explicit pause still
            // belongs to the group even when the viewer immediately leaves.
            guard self.client === client, action != "Ready" || mine == turn else { return }
            do { try await client?.syncPlay(action, body) }
            catch {
                guard mine == turn, self.client === client else { return }
                manager?.message = "Lost contact with the group."
                disconnect()
            }
        }
    }

    func requestItem(at index: Int) {
        if let id = lastQueue?.playlist[safe: index]?.playlistItemId { send("SetPlaylistItem", ["playlistItemId": id]) }
    }

    func requestMore(_ items: [Item], next: Bool) {
        struct Body: Encodable { var itemIds: [String]; var mode: String }
        send("Queue", Body(itemIds: items.map(\.id), mode: next ? "QueueNext" : "Queue"))
    }

    func requestRemoval(_ indices: [Int]) {
        struct Body: Encodable { var playlistItemIds: [String]; let clearPlaylist = false; let clearPlayingItem = false }
        let ids = indices.compactMap { lastQueue?.playlist[safe: $0]?.playlistItemId }
        if !ids.isEmpty { send("RemoveFromPlaylist", Body(playlistItemIds: ids)) }
    }

    func requestMove(from offsets: IndexSet, to destination: Int) {
        struct Body: Encodable { var playlistItemId: String; var newIndex: Int }
        guard let list = lastQueue?.playlist else { return }
        let to = destination - offsets.filter { $0 < destination }.count
        let moves = offsets.enumerated().compactMap { index, offset in
            list[safe: offset].map { Body(playlistItemId: $0.playlistItemId, newIndex: to + index) }
        }
        let client = client, id = groupID
        Task {
            for move in moves {
                guard id == groupID, isShared else { return }
                try? await client?.syncPlay("MovePlaylistItem", move)
            }
        }
    }

    func requestRepeat(_ mode: RepeatMode) { send("SetRepeatMode", ["mode": mode.rawValue]) }
    func requestShuffle(_ on: Bool) { send("SetShuffleMode", ["mode": on ? "Shuffle" : "Sorted"]) }

    func requestNext(automatic: Bool = false) {
        // The previous player can finish after the server has selected the new entry.
        if automatic && opening { return }
        // After the last one the server has nothing more to say.
        if automatic { goesOnUntil = manager?.nextEntry == nil ? .distantPast : .now + patience }
        if let id = currentEntry { send("NextItem", ["playlistItemId": id]) }
    }
    func requestPrevious() { if let id = currentEntry { send("PreviousItem", ["playlistItemId": id]) } }

    private struct StateBody: Encodable, Sendable { let when: String; let positionTicks: Int64; let isPlaying: Bool; let playlistItemId: String }

    private func stateBody(playing: Bool) -> StateBody? {
        guard let manager, let id = currentEntry else { return nil }
        return StateBody(when: isoString(clock.now()), positionTicks: Int64(manager.syncPosition * ticksPerSecond), isPlaying: playing, playlistItemId: id)
    }

    /// Called on player events as well as a timer. Ready must describe the new frame,
    /// or Jellyfin will respond with another seek to exactly the same place.
    func check() {
        guard isShared, !opening, let manager else { return }
        if pending != nil {
            if commandTask == nil { schedule() }
            return
        }
        let now = GroupClock.uptime
        if let ready {
            if manager.error != nil { self.ready = nil; return }
            if now - ready.since >= 30 {
                stepAway()
                manager.message = "Couldn't reach the group's position."
                return
            }
            guard !manager.isPreparing, !manager.isBuffering, !manager.airPlay.isSeeking,
                  manager.isLive || abs(manager.syncPosition - ready.target) < 0.3 else { return }
            self.ready = nil
            report(playing: false)
            return
        }
        guard let playing else { return }
        if manager.isPreparing || manager.isBuffering || manager.airPlay.isSeeking {
            // Changing speed can briefly put mpv into seeking. Immediately
            // undoing the change here makes it seek again on every correction.
            let start = stalled ?? now
            stalled = start
            if buffering == nil, now - start >= 0.5, let body = stateBody(playing: !manager.isPaused) {
                let client = client
                buffering = Task { try? await client?.syncPlay("Buffering", body) }
                drift = GroupClock.Drift()
                macDrift = GroupClock.MacDrift()
                manager.groupRate(1)
            }
            return
        }
        stalled = nil
        if let buffering {
            let mine = turn
            self.buffering = nil
            self.playing = nil
            Task {
                await buffering.value
                if turn == mine { report(playing: !manager.isPaused) }
            }
            return
        }
        guard !manager.isPaused, !manager.isLive else { return }
        let target = playing.position + clock.now().timeIntervalSince(playing.when)
        guard target >= 0, manager.duration <= 0 || target < manager.duration else { return }
        if Platform.isMac, !manager.airPlay.isActive {
            // AirPlay may have handed back a temporary speed correction.
            if manager.effectiveSpeed != 1 { manager.groupRate(1) }
            if let destination = macDrift.destination(target: target, position: manager.syncPosition, at: now),
               manager.duration <= 0 || destination < manager.duration {
                jump(to: destination)
            }
            return
        }
        guard let correction = drift.sample(error: target - manager.syncPosition, rate: manager.effectiveSpeed,
                                            sinceJump: now - jumped, at: now) else { return }
        switch correction {
        case let .rate(value): manager.groupRate(value)
        case .seek: jump(to: target)
        }
    }

    private func jump(to target: Double) {
        jumped = GroupClock.uptime
        macDrift.jumped(at: jumped)
        manager?.groupRate(1)
        manager?.applySeek(target)
    }

    private func report(playing: Bool) {
        guard let body = stateBody(playing: playing) else { return }
        // If this device was the last to recover, Jellyfin can resume everyone
        // else without sending it another command. Its old timeline is obsolete.
        if playing, let date = parseDate(body.when) { self.playing = (date, Double(body.positionTicks) / ticksPerSecond) }
        control("Ready", body)
    }

    private func watchBuffering() {
        bufferTask?.cancel()
        bufferTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self else { return }
                check()
            }
        }
    }

    private func startClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                guard let client = self?.client else { return }
                let sent = GroupClock.uptime
                if let answer: Clock = try? await client.get("/GetUtcTime"), !Task.isCancelled, self?.client === client,
                   let received = parseDate(answer.requestReceptionTime), let replied = parseDate(answer.responseTransmissionTime),
                   let ping = self?.clock.measure(sent: sent, back: GroupClock.uptime, received: received, replied: replied) {
                    self?.send("Ping", ["ping": ping])
                    self?.schedule()
                }
                count += 1
                do { try await Task.sleep(for: .milliseconds(count < 4 ? 150 : 15000)) } catch { return }
            }
        }
    }
}
