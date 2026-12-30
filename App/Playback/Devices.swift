import SwiftUI

/// What another device is playing. The server hears from it every ten seconds or so, and in between this counts on by itself.
struct RemotePlayer: Identifiable, Equatable {
    /// Something that was asked for here. It holds until the other device says the same, or has had the time to.
    private struct Wish<Value: Equatable>: Equatable {
        var value: Value?
        var until = Date.distantPast

        mutating func make(_ new: Value, _ now: Date) { value = new; until = now + 8 }
        mutating func settle(_ said: Value, _ now: Date) -> Value {
            if let value, value != said, now < until { return value }
            value = nil
            return said
        }
    }

    private(set) var session: RemoteSession
    private(set) var isPaused: Bool
    private(set) var isMuted: Bool
    private(set) var volume: Int?
    private(set) var audio: Int?
    /// Below zero for none.
    private(set) var subtitle: Int
    /// Where it was at some moment, and what the server last said about that.
    private var place: Double, since: Date, said: Double
    private var heard: Date
    /// Since when the server says that nothing is on.
    fileprivate var missed: Date?
    private var wantsPause = Wish<Bool>(), wantsMute = Wish<Bool>(), wantsVolume = Wish<Int?>(), wantsAudio = Wish<Int?>(), wantsSubtitle = Wish<Int>(), wantsPlace = Wish<Double>()

    init(_ session: RemoteSession, at now: Date = .now) {
        self.session = session
        let state = session.playState
        isPaused = state?.isPaused == true
        isMuted = state?.isMuted == true
        volume = state?.volumeLevel
        audio = state?.audioStreamIndex
        subtitle = state?.subtitleStreamIndex ?? -1
        said = Double(state?.positionTicks ?? 0) / ticksPerSecond
        place = said
        since = now
        heard = now
    }

    var id: String { session.id ?? "" }
    var item: Item? { session.nowPlayingItem }
    var deviceName: String { session.name }
    var duration: Double { item?.runtime ?? 0 }
    /// An app that isn't connected can be seen but not told anything.
    var canControl: Bool { session.supportsRemoteControl != false }
    var canSeek: Bool { canControl && session.playState?.canSeek != false && duration > 0 }
    func takes(_ command: String) -> Bool { canControl && session.supportedCommands?.contains(command) == true }

    func position(at now: Date = .now) -> Double {
        let now = place + (isPaused ? 0 : max(0, now.timeIntervalSince(since)))
        return max(0, duration > 0 ? min(now, duration) : now)
    }

    /// Takes in what the server says now.
    mutating func hear(_ new: RemoteSession, at now: Date = .now) {
        guard new.nowPlayingItem?.id == item?.id else { self = RemotePlayer(new, at: now); return }
        let state = new.playState, told = Double(state?.positionTicks ?? 0) / ticksPerSecond
        let guess = position(at: now), gap = now.timeIntervalSince(heard)
        let paused = wantsPause.settle(state?.isPaused == true, now)
        // The device hasn't heard of the new place yet, or its own is only a few seconds behind.
        let isSeeking = wantsPlace.value.map { _ in now < wantsPlace.until && abs(told - guess) > 5 } ?? false
        if !isSeeking { wantsPlace.value = nil }
        let isBehind = !paused && (told == said || (guess >= told - 1 && guess <= told + gap + 1.5))
        place = isSeeking || isBehind || paused != (state?.isPaused == true) ? guess : told
        since = now
        said = told
        heard = now
        missed = nil
        session = new
        isPaused = paused
        isMuted = wantsMute.settle(state?.isMuted == true, now)
        volume = wantsVolume.settle(state?.volumeLevel, now)
        audio = wantsAudio.settle(state?.audioStreamIndex, now)
        subtitle = wantsSubtitle.settle(state?.subtitleStreamIndex ?? -1, now)
    }

    // MARK: What's asked of it shows at once

    mutating func pause(_ on: Bool, at now: Date = .now) { place = position(at: now); since = now; isPaused = on; wantsPause.make(on, now) }
    mutating func seek(to time: Double, at now: Date = .now) { place = max(0, duration > 0 ? min(time, duration) : time); since = now; wantsPlace.make(place, now) }
    mutating func setVolume(_ new: Int, at now: Date = .now) { volume = new; wantsVolume.make(new, now); if new > 0, isMuted { mute(false, at: now) } }
    mutating func mute(_ on: Bool, at now: Date = .now) { isMuted = on; wantsMute.make(on, now) }
    mutating func pickAudio(_ index: Int, at now: Date = .now) { audio = index; wantsAudio.make(index, now) }
    mutating func pickSubtitle(_ index: Int, at now: Date = .now) { subtitle = index; wantsSubtitle.make(index, now) }
}

/// The other screens and speakers of this account: what they're playing, and the one that things are sent to from here.
@MainActor @Observable
final class Devices {
    private(set) var available: [RemoteSession] = []
    /// Where anything that's played goes, when that isn't here.
    private(set) var target: RemoteSession?
    /// Everything that's on elsewhere, in the order it was found.
    private(set) var playing: [RemotePlayer] = []
    private var shownID: String?
    /// Those that were put away, with when they last played. They come back with whatever they play after a break.
    private var hidden: [String: Date] = [:]
    /// What was just stopped from here. The server can take a moment to say so too.
    @ObservationIgnored private var stopped: [String: (item: String, until: Date)] = [:]
    /// Where each of them was, and since when the server has been saying that.
    @ObservationIgnored private var places: [String: (item: String, ticks: Int64, since: Date)] = [:]

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var soonTask: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var handover: Task<Void, Never>?
    @ObservationIgnored private var lostAt: Date?
    @ObservationIgnored private var sentAt = Date.distantPast
    /// Whether somebody is using another app. Then nobody sees what's asked for.
    @ObservationIgnored var isAway = false { didSet { if oldValue, !isAway, pollTask != nil { follow() } } }
    /// Whether the page about it is open. Then it's asked for more often.
    @ObservationIgnored var isWatched = false { didSet { if isWatched, !oldValue { follow() } } }

    /// The one that the page is about.
    var shown: RemotePlayer? { playing.first { $0.id == shownID } }
    /// What the bar at the foot of every page is about: the device that was chosen, also when nothing is on, or else one that's playing.
    var bar: RemotePlayer? {
        if let target { return playing.first { $0.id == target.id } ?? RemotePlayer(target) }
        return shown.flatMap { hidden[$0.id] == nil ? $0 : nil }
    }

    // MARK: Keeping up

    func refresh() async {
        guard let client = model?.client else { available = []; playing = []; return }
        let found = try? await client.sessions()
        guard client === model?.client else { return }
        guard let found else {
            // A connection that comes right back leaves everything as it was.
            if let lostAt, Date.now.timeIntervalSince(lostAt) > 30 { take([]) } else if lostAt == nil { lostAt = .now }
            return
        }
        lostAt = nil
        take(found)
    }

    func take(_ sessions: [RemoteSession], at now: Date = .now) {
        available = sessions.filter { $0.supportsRemoteControl != false && !($0.playableMediaTypes ?? []).isEmpty }
        if let id = target?.id { target = available.first { $0.id == id } ?? target }
        stopped = stopped.filter { now < $0.value.until }
        var on = sessions.filter { one in
            guard let id = one.id, let item = one.nowPlayingItem else { return false }
            return stopped[id]?.item != item.id && !isStill(one, id, item, at: now)
        }
        places = places.filter { place in sessions.contains { $0.id == place.key } }
        var next: [RemotePlayer] = [], isWaiting = false
        for var player in playing {
            if let at = on.firstIndex(where: { $0.id == player.id }) { player.hear(on.remove(at: at), at: now); next.append(player) }
            else {
                // Between two episodes, and while a device opens the same one in another way, nothing is on for a moment.
                let since = player.missed ?? now
                player.missed = since
                if now.timeIntervalSince(since) < 5 { next.append(player); isWaiting = true }
            }
        }
        playing = next + on.map { RemotePlayer($0, at: now) }
        for (id, last) in hidden {
            if playing.contains(where: { $0.id == id }) { hidden[id] = now } else if now.timeIntervalSince(last) > 60 { hidden[id] = nil }
        }
        if shown == nil { moveOn() }
        if isWaiting { look(after: 2) }
    }

    /// The server takes minutes to notice that an app is gone, such as on a TV that was switched off. What plays is somewhere else at least every ten seconds.
    private func isStill(_ session: RemoteSession, _ id: String, _ item: Item, at now: Date) -> Bool {
        guard item.runtime > 0, session.playState?.isPaused != true else { places[id] = nil; return false }
        let ticks = session.playState?.positionTicks ?? 0
        if let last = places[id], last.item == item.id, last.ticks == ticks { return now.timeIntervalSince(last.since) >= 45 }
        places[id] = (item.id, ticks, now)
        return false
    }

    /// What was shown is over. The page goes on with another device that something is on.
    private func moveOn() {
        let wasShown = shownID != nil, open = playing.filter { hidden[$0.id] == nil }
        shownID = (open.first { !$0.isPaused } ?? open.first)?.id
        if wasShown, shownID == nil { model?.leave(.elsewhere) }
    }

    /// Asks again and again for as long as the app is open. The server says when something starts or stops, so with nothing on this is only for what was missed.
    func follow() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let self else { return }
                // What was just sent there begins any moment.
                let isClose = isWatched || Date.now.timeIntervalSince(sentAt) < 15
                try? await Task.sleep(for: .seconds(isAway || target == nil && playing.isEmpty ? 30 : isClose ? 2 : 5))
            }
        }
    }

    func rest() { pollTask?.cancel(); pollTask = nil; soonTask?.cancel() }

    /// Something has just changed on one of them.
    func look(after seconds: Double = 0.4) {
        guard pollTask != nil else { return }
        soonTask?.cancel()
        soonTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.follow() }
        }
    }

    // MARK: Choosing

    func choose(_ session: RemoteSession?) {
        target = session
        guard let id = session?.id else { return }
        hidden[id] = nil
        shownID = id
        follow()
    }

    func show(_ player: RemotePlayer) { shownID = player.id; hidden[player.id] = nil }

    /// Takes the bar away. What's on there goes on.
    func putAway() {
        if let id = bar?.id { hidden[id] = .now }
        choose(nil)
        if let id = shownID, hidden[id] != nil { shownID = playing.first { hidden[$0.id] == nil }?.id }
    }

    func disconnect() { choose(nil) }
    /// Another account has other devices.
    func forget() { rest(); choose(nil); available = []; playing = []; shownID = nil; hidden = [:]; lostAt = nil; places = [:] }

    // MARK: Playing there

    func play(_ item: Item, from position: Double?, shuffled: Bool) {
        guard let client = model?.client else { return }
        Task {
            guard let (items, start) = (try? await QueueBuilder(client: client).build(for: item, shuffled: shuffled)) ?? QueueBuilder.alone(item), !items.isEmpty else { return }
            let ticks = position.map { Int64($0 * ticksPerSecond) } ?? items[start].userData?.playbackPositionTicks ?? 0
            await send(items, at: start, ticks: ticks)
        }
    }

    func play(_ items: [Item], at index: Int) { Task { await send(items, at: index, ticks: 0) } }

    private func send(_ items: [Item], at index: Int, ticks: Int64) async {
        guard let target, let id = target.id, let client = model?.client else { return }
        if items[index].isAudio, let kinds = target.playableMediaTypes, !kinds.contains("Audio") { model?.show("\(target.name) can't play music."); return }
        // The list travels in the URL, so send what's ahead rather than everything.
        let ahead = Array(items[index...].prefix(100))
        do {
            try await client.play(on: id, ids: ahead.map(\.id), startTicks: ticks)
            model?.show("Playing on \(target.name)")
            sentAt = .now
            look(after: 1.5)
        } catch { model?.show("\(target.name) didn't answer.") }
    }

    // MARK: Controlling

    private func change(_ player: RemotePlayer, _ edit: (inout RemotePlayer) -> Void) {
        if let at = playing.firstIndex(where: { $0.id == player.id }) { edit(&playing[at]) }
    }

    private func tell(_ player: RemotePlayer, _ name: String, seek: Double? = nil) {
        guard let client = model?.client else { return }
        Task {
            do { try await client.sendPlaystate(name, to: player.id, seekTicks: seek.map { Int64($0 * ticksPerSecond) }) }
            catch { model?.show("\(player.deviceName) didn't answer.") }
            look()
        }
    }

    private func command(_ player: RemotePlayer, _ name: String, _ arguments: [String: String] = [:]) {
        guard let client = model?.client else { return }
        Task { do { try await client.sendCommand(name, to: player.id, arguments: arguments) } catch { model?.show("\(player.deviceName) didn't answer.") } }
    }

    func togglePlay(_ player: RemotePlayer) {
        let pauses = !player.isPaused
        change(player) { $0.pause(pauses) }
        tell(player, pauses ? "Pause" : "Unpause")
    }

    func seek(_ player: RemotePlayer, to time: Double) { change(player) { $0.seek(to: time) }; tell(player, "Seek", seek: max(0, time)) }
    func skip(_ player: RemotePlayer, by seconds: Double) { seek(player, to: min(player.position() + seconds, max(0, player.duration - 1))) }
    func next(_ player: RemotePlayer) { tell(player, "NextTrack") }
    func previous(_ player: RemotePlayer) { tell(player, "PreviousTrack") }

    func stop(_ player: RemotePlayer) {
        tell(player, "Stop")
        gone(player)
    }

    /// Doesn't wait for the server to say that it's over.
    private func gone(_ player: RemotePlayer) {
        if let item = player.item { stopped[player.id] = (item.id, .now + 6) }
        playing.removeAll { $0.id == player.id }
        if shown == nil { moveOn() }
    }

    /// A drag along the line changes it far more often than the other device can follow.
    func setVolume(_ player: RemotePlayer, _ value: Int) {
        change(player) { $0.setVolume(value) }
        guard volumeTask == nil else { return }
        volumeTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            volumeTask = nil
            if let volume = playing.first(where: { $0.id == player.id })?.volume { command(player, "SetVolume", ["Volume": "\(volume)"]) }
        }
    }

    func toggleMute(_ player: RemotePlayer) { change(player) { $0.mute(!player.isMuted) }; command(player, player.isMuted ? "Unmute" : "Mute") }
    func pickAudio(_ player: RemotePlayer, _ index: Int) { change(player) { $0.pickAudio(index) }; command(player, "SetAudioStreamIndex", ["Index": "\(index)"]) }
    func pickSubtitle(_ player: RemotePlayer, _ index: Int) { change(player) { $0.pickSubtitle(index) }; command(player, "SetSubtitleStreamIndex", ["Index": "\(index)"]) }

    /// Goes on with it on this device, from the same place, and stops it over there.
    func playHere(_ player: RemotePlayer) {
        guard let model, let client = model.client, let item = player.item else { return }
        handover?.cancel()
        let ids = item.isAudio ? (player.session.nowPlayingQueue ?? []).compactMap(\.id) : []
        // If this item is already prewarmed (from opening or hovering ElsewherePage), start immediately without another round trip.
        if ids.count <= 1, model.playback.isReady(for: item).known {
            let now = playing.first { $0.id == player.id } ?? player
            let time = now.position()
            if target?.id == player.id { target = nil }
            if player.canControl { stop(player) } else { hidden[player.id] = .now; gone(player) }
            model.leave(.elsewhere)
            model.playback.play(item, from: time)
            return
        }
        handover = Task {
            var list: [Item] = []
            if ids.count > 1 {
                let around = max(0, (ids.firstIndex(of: item.id) ?? 0) - 20), some = Array(ids[around...].prefix(100))
                let found = (try? await client.items(["ids": some.joined(separator: ",")]).items) ?? []
                list = some.compactMap { id in found.first { $0.id == id } }
            }
            let whole = list.first { $0.id == item.id } == nil ? try? await client.item(item.id) : nil
            guard client === model.client, !Task.isCancelled else { return }
            let now = playing.first { $0.id == player.id } ?? player
            // It went on to the next one meanwhile, so that's the one to take over.
            guard now.item?.id == item.id else { return playHere(now) }
            guard whole != nil || !list.isEmpty else { return model.show("The server didn't answer.") }
            let time = now.position()
            if target?.id == player.id { target = nil }
            if player.canControl { stop(player) } else { hidden[player.id] = .now; gone(player) }
            model.leave(.elsewhere)
            if let whole { model.playback.play(whole, from: time) } else if let at = list.firstIndex(where: { $0.id == item.id }) { model.playback.play(list, at: at, from: time) }
        }
    }
}

extension RemoteSession {
    var name: String { deviceName ?? client ?? "Another device" }
    /// The server writes the same ID with and without dashes.
    func belongs(to user: String) -> Bool { userId.map { sameID($0, user) } ?? false }
}

func sameID(_ a: String, _ b: String) -> Bool { a.replacingOccurrences(of: "-", with: "").lowercased() == b.replacingOccurrences(of: "-", with: "").lowercased() }

extension JellyfinClient {
    /// Tells the server what this device can be asked to do from another device.
    func announce() async throws {
        struct Body: Encodable, Sendable {
            let playableMediaTypes = ["Video", "Audio", "Photo", "Book"]
            let supportedCommands = [
                "VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute", "SetVolume", "SetAudioStreamIndex", "SetSubtitleStreamIndex",
                "DisplayContent", "GoHome", "GoToSearch", "DisplayMessage", "SetRepeatMode", "SetShuffleQueue", "PlayNext", "PlayState", "ToggleFullscreen", "PlayMediaSource",
            ]
            let supportsMediaControl = true
            let supportsPersistentIdentifier = true
        }
        try await post("/Sessions/Capabilities/Full", body: Body())
    }
}
