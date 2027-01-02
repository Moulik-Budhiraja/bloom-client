import AVFoundation
import MPVUI
import Observation
import SwiftUI

struct QueueEntry: Identifiable, Hashable, Sendable {
    let id = UUID()
    var item: Item
    /// Trailers and other clips played before a film, which don't belong in history or the queue list.
    var isIntro = false
}

enum RepeatMode: String, CaseIterable, Sendable { case none = "RepeatNone", all = "RepeatAll", one = "RepeatOne" }
enum PlayMethod: String, Sendable { case direct = "DirectPlay", stream = "DirectStream", transcode = "Transcode" }

enum SleepTimer: Equatable {
    case at(Date, minutes: Int)
    case endOfItem
}

/// A moment that knows how many seconds ago it was, and how many of them the device was asleep.
struct Moment {
    private let start = ContinuousClock.now, startAwake = SuspendingClock.now
    var age: Double { start.duration(to: .now) / .seconds(1) }
    var slept: Double { age - startAwake.duration(to: .now) / .seconds(1) }
}

enum VideoFit: String, CaseIterable {
    case fit, fill, stretch
    var title: String { switch self { case .fit: "Fit"; case .fill: "Fill"; case .stretch: "Stretch" } }
}

/// Plays a queue of videos or music and keeps the server informed.
@MainActor @Observable
final class PlaybackManager {
    // MARK: State the interface reads

    private(set) var queue: [QueueEntry] = []
    private(set) var index = 0
    /// The current item with its chapters, streams and artwork.
    private(set) var item: Item?
    private(set) var source: MediaSource?
    private(set) var method = PlayMethod.direct
    private(set) var player: MPVPlayer?
    /// What was on the screen of a video that was just closed, for as long as that takes to fade away.
    private(set) var leaving: Leaving?
    struct Leaving { let player: MPVPlayer, position, duration: Double, chapters: [Chapter], isPaused: Bool }
    private(set) var error: String? { didSet { retrySelection = nil; startOver = nil; isUnopened = false } }
    /// What failed has never been open. For a show or a list the item doesn't tell.
    @ObservationIgnored private(set) var isUnopened = false
    /// A receiver can be chosen again before this device has ever played the film.
    private struct Retry {
        let place: Double?
        let ask: () -> Void
        var receiverOnly = false
    }
    @ObservationIgnored private var retrySelection: Retry?
    /// The same for what failed because the server couldn't be reached. That also starts once it's found.
    @ObservationIgnored private var startOver: (() -> Void)?
    /// What had already gone wrong with what's on when something else was picked.
    @ObservationIgnored private var failedBefore: (text: String, again: Retry?)?
    /// True from choosing something until its first frame.
    private(set) var isPreparing = false
    /// What the player really has open, which lags behind `item` while the next one is being fetched.
    private(set) var openedID: String?
    /// Playing a download with no server to ask.
    @ObservationIgnored private var isOffline = false
    /// It's a smaller copy that was made here, whose subtitles are files beside it.
    @ObservationIgnored private var isConverted = false
    /// A show or a list has no item that would tell, so what's looked up counts too.
    var showsStaleFrame: Bool { !airPlay.isActive && (openedID != item?.id || isPreparing && isMovingOn) }
    private(set) var segments: [Segment] = []
    private(set) var previews: PreviewImages? {
        didSet { oldValue?.expect(nil) }
    }
    private(set) var lyrics: Lyrics?

    var audioIndex: Int?
    var subtitleIndex: Int? { didSet { prepareSmallWindow() } }
    var secondSubtitleIndex: Int? { didSet { prepareSmallWindow() } }
    var audioDelay = 0.0
    var subtitleDelay = 0.0
    private(set) var speed = 1.0
    private(set) var repeatMode = RepeatMode.none
    private(set) var isShuffled = false
    private(set) var bitrateLimit: Int?
    var fit = VideoFit.fit
    private(set) var sleepTimer: SleepTimer?
    private(set) var asksStillWatching = false
    /// Hides the "next episode" card for the current item.
    var dismissedUpNext = false
    private(set) var captions = TextSubtitleSnapshot()

    /// Whether the video fills the window. Playback carries on in picture in picture when it doesn't.
    var showsPlayer = false
    var showsLyrics = false
    var message: String?

    // MARK: Collaborators

    let preferences: Preferences
    private(set) var client: JellyfinClient?
    let airPlay: AirPlayEngine
    let sync = SyncPlay()
    /// Called when a watched state or resume point changes, so lists can refresh, with what was stopped once the server knows.
    @ObservationIgnored var onLibraryChange: ((Item?) -> Void)?
    @ObservationIgnored var onStart: ((Item) -> Void)?

    @ObservationIgnored private var originalOrder: [QueueEntry] = []
    @ObservationIgnored private var playSession: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var autoplayed = 0
    @ObservationIgnored private var reportedStart = false
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastPosition = 0.0
    /// The saved place that something went on from, how often the place had been changed by then, whether it may still start a little before that, and where it was last seen.
    @ObservationIgnored private var resumed = (place: 0.0, seeks: 0, early: false, seen: 0.0)
    @ObservationIgnored private var tracksApplied = false
    /// Which of the film's own subtitle tracks the player was last told to show.
    @ObservationIgnored private var shownSubtitle: Int?
    @ObservationIgnored private var skipped = Set<String>()
    @ObservationIgnored private var fallback = Fallback.none
    /// One failure arrives as several events; only the first may move on to the next fallback.
    @ObservationIgnored private var isRecovering = false
    /// What the server is being asked about, until that opens. The player still has what was on before.
    private var lookedUp: String?
    /// Whether what's being looked up opens paused. Someone may pause or go on before there's anything to pause.
    private var isMeantToPause = false { didSet { if isMeantToPause != oldValue { nowPlaying.stateChanged() } } }
    /// It's something else than what the player has.
    private var isMovingOn: Bool { lookedUp != nil && lookedUp != openedID }
    @ObservationIgnored private var loadGeneration = 0
    /// How often the place was changed, by anyone.
    @ObservationIgnored private var seeks = 0
    /// When what's being opened was picked. It counts through every step, because the device may go to sleep in any of them.
    @ObservationIgnored private var pickedAt = Moment()
    /// Leaving can cancel a selection even while we're still looking up the episodes to send.
    @ObservationIgnored private var groupPick: (load: Int, request: UUID?)?
    var pickedForGroup: Bool { groupPick?.load == loadGeneration && groupPick?.request != nil }
    /// Where the stream broke off before its end, so a file that really is short is only tried again once.
    @ObservationIgnored private var brokeOffAt: Double?
    /// What the system is asked to keep awake.
    @ObservationIgnored private(set) var activity: (options: ProcessInfo.ActivityOptions, token: NSObjectProtocol)?
    @ObservationIgnored private var userTracks: UserTracks?
    @ObservationIgnored private var audioPicks = 0
    @ObservationIgnored private var subtitlePicks = 0
    /// Whether the server is on this network.
    @ObservationIgnored var isAtHome = true
    /// Finds that out after the server was found at another address.
    @ObservationIgnored private var newPlace: Task<Void, Never>?
    /// What the server is being asked right now, to put it to another address.
    @ObservationIgnored private var questions: [UUID: () -> Void] = [:]
    /// Where the stream was last opened, and by which load. Nothing when it comes from the reserve, which moves by itself.
    @ObservationIgnored private var opening: (at: JellyfinClient, load: Int)?
    /// How many checks of the server's address are under way. It may be about to be found at another one.
    @ObservationIgnored var addressChecks = 0
    /// The address that answers when the one in use fails.
    @ObservationIgnored private var standIn: JellyfinClient?
    /// Where streams come from. The one in use, whoever answered, because the app may just have left the other.
    var streamClient: JellyfinClient? { standIn ?? client }
    /// On a mobile connection, or one that's meant to be used sparingly.
    @ObservationIgnored var isMetered = false { didSet { reserve?.reach = reach } }
    /// The parts of the film that are kept here, and what they're of. Nothing when it isn't read straight from its file on the server.
    @ObservationIgnored private(set) var reserve: Reserve?
    @ObservationIgnored private var reserved: Film?
    /// The film that something went wrong with when it was read from there.
    @ObservationIgnored private var shunned: Film?
    private struct Film: Equatable { let id: String, source: String?, size: Int64, tag: String? }
    /// Where the film is on its way to. Everything shows this place until the picture is there too, except for those who watch together: the others have to know when it really is.
    private struct Aim { let time: Double, since: TimeInterval; var hasLeft = false }
    @ObservationIgnored private var aim: Aim?
    /// How far the last skip landed from where it was meant to go, and when that was.
    @ObservationIgnored private var owed = 0.0
    @ObservationIgnored private var lastSkip = 0.0
    @ObservationIgnored private var glide = Glide()
    @ObservationIgnored private var lastLook = -Double.infinity
    @ObservationIgnored private var lookTask: Task<Void, Never>?
    @ObservationIgnored private var sparePlayer: MPVPlayer?
    @ObservationIgnored private var spareTask: Task<Void, Never>?
    @ObservationIgnored private var widenTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchedNextID: String?
    @ObservationIgnored private(set) lazy var nowPlaying = NowPlayingCenter(self)

    /// What to try next when a file won't play.
    private enum Fallback: Int { case none, metal, transcode }
    /// The languages someone picked, carried over to the next episode.
    private struct UserTracks { var audio: MediaStream?; var subtitle: MediaStream?; var subtitlesOff = false; var changedAudio = false; var changedSubtitle = false }

    init(preferences: Preferences, airPlay: AirPlayEngine? = nil) {
        self.preferences = preferences
        self.airPlay = airPlay ?? AirPlayEngine()
        sync.manager = self
        self.airPlay.manager = self
    }

    func use(_ client: JellyfinClient?) {
        // The same account at another address keeps playing: a download needs no server, and a stream may still be buffered.
        if self.client?.token != client?.token { stop(); dropSpare() }
        // This also comes a moment after the app starts and whenever the network changes, mostly with nothing new.
        if self.client?.token != client?.token || self.client?.base != client?.base || self.client?.userID != client?.userID { dropReadiness(); standIn = nil }
        // The next song is asked for again in any case. It would still wait on the network that was left, and stand still once it plays.
        forget { $0.item.isAudio }
        following = nil
        let moves = self.client?.token == client?.token && self.client?.base != client?.base
        self.client = client
        sync.client = client
        if client != nil { warmSpare(after: 0.05) } else { dropSpare() }
        // The rest of the film comes from the new address. Over AirPlay something else may be on than what's open here.
        if let client, let reserve, let item, let source, openedID == item.id, reserved == film(item, source), case let (url, .direct)? = try? streamURL(client, item: item, source: source, session: playSession) {
            reserve.move(to: url, headers: Self.headers(client))
            // So do its subtitles, also when this address had failed when the film was opened.
            standIn = nil
        }
        let place = Task {
            let isNear = await client?.isOnLocalNetwork() ?? true
            if self.client === client { isAtHome = isNear }
        }
        if moves { newPlace = place; moved() } else if startOver != nil, let client {
            // It may be back where it was. The error waits until that's known.
            addressChecks += 1
            Task {
                defer { addressChecks -= 1 }
                if (try? await client.publicInfo()) != nil, self.client === client { startsOver() }
            }
        }
    }

    // MARK: Moving to another address

    /// Asks the server something that playback waits for. When the server is found at another address meanwhile, that one is asked too, because the
    /// old one may never answer. It may just as well be about to, so the first answer counts, and it's an error once nobody is left who could give one.
    /// - Parameter first: who is asked before the address in use, because the stream comes from there.
    /// - Parameter unused: gets an answer that came too late, and who gave it.
    func ask<Answer: Sendable>(_ question: @escaping @MainActor (JellyfinClient) async throws -> Answer, first: JellyfinClient? = nil, unused: (@MainActor (JellyfinClient, Answer) -> Void)? = nil) async throws -> Answer {
        let (_, result) = try await askAtAddress(question, first: first, unused: unused)
        return result
    }

    /// A channel has to be closed at the address that opened it, even if the app has moved again.
    func askAtAddress<Answer: Sendable>(_ question: @escaping @MainActor (JellyfinClient) async throws -> Answer, first: JellyfinClient? = nil, unused: (@MainActor (JellyfinClient, Answer) -> Void)? = nil) async throws -> (JellyfinClient, Answer) {
        guard client != nil, !Task.isCancelled else { throw CancellationError() }
        let id = UUID(), generation = loadGeneration
        let (answers, answer) = AsyncStream.makeStream(of: (JellyfinClient, Result<Answer, any Error>).self)
        var asked: [Task<Void, Never>] = [], last: URL?, isAnswered = false
        // Cancellation can end the wait after an answer arrives but before the loop takes it.
        var unclaimed: (JellyfinClient, Answer)?
        /// Puts it to the address in use, unless that's where it was put before, something else is playing by now, or it was picked long ago and hasn't begun.
        func put() {
            guard let client = last == nil ? first ?? client : client, client.base != last, generation == loadGeneration, last == nil || reportedStart || !isLongAgo else { return }
            last = client.base
            asked.append(Task {
                do {
                    let found = try await question(client)
                    if isAnswered { unused?(client, found); return }
                    isAnswered = true
                    if unused != nil { unclaimed = (client, found) }
                    answer.yield((client, .success(found)))
                } catch { answer.yield((client, .failure(error))) }
            })
        }
        put()
        questions[id] = put
        defer {
            questions[id] = nil
            isAnswered = true
            if let (client, found) = unclaimed { unused?(client, found) }
            if unused == nil { for task in asked { task.cancel() } }
        }
        var failures = 0, failed: URL?, refusal: JellyfinError?
        for await (client, result) in answers {
            switch result {
            case let .success(found):
                // Stop can arrive in the same turn as the answer. Leave its channel for defer to close.
                if unused != nil { try Task.checkCancellation() }
                unclaimed = nil
                // Once something else is being opened, this says nothing about where that comes from.
                if generation == loadGeneration { if client.base == self.client?.base { standIn = nil } else if failed == self.client?.base { standIn = client } }
                return (client, found)
            case let .failure(error):
                failures += 1
                failed = client.base
                // What a server said is worth more than that nobody is there at another address.
                if refusal == nil, let error = error as? JellyfinError, !error.isSilence { refusal = error }
                if failures == asked.count { throw refusal ?? error }
            }
        }
        throw CancellationError()
    }

    /// Carries on at the new address with what's still waiting for the old one. What already plays is left alone.
    private func moved() {
        for put in questions.values { put() }
        // The old address may have failed at once, when there was no other to ask.
        if startsOver() { return }
        guard let client, let opening, opening.load == loadGeneration, opening.at.base != client.base, isWaitingForStream else { return }
        Task {
            // The player would wait a minute for an address that's gone. One that's still there will send something any moment, and starting over would only take longer.
            let isThere = (try? await within(seconds: grace) { try await opening.at.publicInfo() }) != nil
            // The app may have gone back to it meanwhile.
            guard !isThere, self.client?.base != opening.at.base, self.opening != nil, opening.load == loadGeneration, isWaitingForStream else { return }
            self.opening = nil
            if let source { await close(source, at: self.client) }
            guard opening.load == loadGeneration else { return }
            reopen(paused: isPaused, unlessItPlays: true)
        }
    }

    /// The server answers, so what failed because it didn't is asked for again.
    @discardableResult private func startsOver() -> Bool {
        guard let again = startOver, !isLongAgo else { return false }
        startOver = nil
        again()
        return true
    }

    /// An open channel keeps a tuner busy, and there may be only one.
    func close(_ source: MediaSource, at opener: JellyfinClient?) async {
        guard source.requiresClosing == true, let live = source.liveStreamId, let opener else { return }
        var place = opener
        if let client, client.token == opener.token, client.base != opener.base {
            // The address that opened it may be gone, and a channel can be waiting for this. It's the same server at the one in use.
            let isThere = (try? await within(seconds: grace) { try await opener.publicInfo() }) != nil
            if !isThere { place = client }
        }
        try? await place.post("/LiveStreams/Close", ["liveStreamId": live])
    }

    /// The player has a stream to open and nothing has come from it yet.
    private var isWaitingForStream: Bool { isPreparing && !tracksApplied && error == nil && !airPlay.isActive }

    // MARK: Derived

    var entry: QueueEntry? { queue.indices.contains(index) ? queue[index] : nil }
    var isActive: Bool { entry != nil }
    var isAudio: Bool { entry?.item.isAudio == true }
    var isAudiobook: Bool { entry?.item.type == "AudioBook" }
    var isVideo: Bool { isActive && !isAudio }
    var isLive: Bool { entry?.item.isChannel == true || source?.isInfiniteStream == true }
    /// How far a live channel is through what it's showing.
    var program: Item? { isLive ? item?.currentProgram?.value : nil }
    var programProgress: Double {
        guard let start = program?.programStart, let end = program?.programEnd, end > start else { return 1 }
        return min(1, max(0, clock.timeIntervalSince(start) / end.timeIntervalSince(start)))
    }
    private(set) var clock = Date()
    /// When another device last steered what's on. It shows what came of that itself, so for a moment nothing here comes up for it.
    @ObservationIgnored var steeredAt = Date.distantPast
    var isSteered: Bool { abs(steeredAt.timeIntervalSinceNow) < 3 }
    @ObservationIgnored private var openedAt: Date?
    var offersPlay: Bool { isPaused && !sync.isStarting }
    /// How long the server may take to send something.
    @ObservationIgnored var patience = 60.0
    /// How long the old address has after a move, to show that it's still there.
    @ObservationIgnored var grace = 1.0
    /// How long after it was picked something that failed may still start by itself. A song's error only shows for a moment.
    /// While it's awaited it doesn't matter how long that takes, unless the device was asleep.
    @ObservationIgnored var startsOverWithin = (video: 60.0, song: 10.0, asleep: 60.0)
    private var isLongAgo: Bool { error == nil ? pickedAt.slept >= startsOverWithin.asleep : pickedAt.age >= (showsPlayer ? startsOverWithin.video : startsOverWithin.song) }
    var isPaused: Bool {
        if airPlay.isActive { return airPlay.isPaused }
        // A player that was stopped calls that a pause, whatever comes next. One that has failed or ended doesn't, but nothing goes on there after an error.
        if isMovingOn || isPreparing && player?.state == .stopped { return isMeantToPause }
        return error != nil && player?.state.isTerminal == true || player?.isPaused ?? leaving?.isPaused ?? true
    }
    /// Always exact, but views reading it only update a few times a second. The player itself reports every frame.
    var position: Double {
        _ = beats
        if airPlay.isActive { return airPlay.position }
        if showsStaleFrame { return 0 }
        // A player that has stopped gives the length or nothing as its place. What opens next goes on from where it broke off, and whoever skips counts from there too.
        if isPreparing || error != nil || failedBefore != nil, player?.state.isTerminal == true { return lastPosition }
        return (sync.isActive ? nil : aim?.time) ?? player?.currentPosition.seconds ?? leaving?.position ?? 0
    }
    /// AirPlay refreshes its labels twice a second. Drift needs the current frame.
    var syncPosition: Double {
        if airPlay.isActive, airPlay.player.currentTime().isNumeric { return airPlay.player.currentTime().seconds }
        return position
    }
    /// Where to go on. After a failure the player's own place can be anywhere, and what never opened or is still looked up has none yet.
    var resumePlace: Double {
        if error == nil, !showsStaleFrame { return reachedPlace }
        if openedID == item?.id { return lastPosition }
        return retrySelection?.place ?? item?.resumePosition ?? 0
    }
    /// Something is asked for and hasn't been opened yet.
    var isLookingUp: Bool { lookedUp != nil }
    /// The list still belongs to the last selection until the new one arrives.
    var isChoosingQueue: Bool { isPreparing && !sync.isActive && lookedUp != nil && lookedUp != entry?.item.id }
    var bufferedEnd: Double {
        _ = beats
        let here = position
        if showsStaleFrame { return here }
        if airPlay.isActive { return here + airPlay.ahead }
        // The player still reports the old buffer during a seek. An estimated file offset can also be far from the picture.
        let own = currentBuffer?.bufferedEnd?.seconds ?? here
        guard let reserve, reserve.index?.isExact == true else { return max(here, own) }
        return max(own, reserve.end(from: here))
    }
    private var currentBuffer: MPVBufferStatus? { aim == nil && player?.state != .seeking ? player?.currentBufferStatus : nil }
    private var playerLimit: Int64 { reserve == nil ? Self.cacheBytes : Self.littleCache }
    /// The film has little in store, so nothing else should take the connection from it.
    @ObservationIgnored private(set) var needsConnection = false
    /// Told about it again and again, on the screen or not.
    @ObservationIgnored var askForConnection: ((Bool) -> Void)?
    @ObservationIgnored private var isStreaming = false
    @ObservationIgnored private var channel = ChannelStore()
    @ObservationIgnored private var receiver = ReceiverStore()
    /// The same for a film that the server converts.
    @ObservationIgnored private var converted = ReceiverStore()
    /// Where the receiver was when it was last looked at. Nothing while there's none.
    @ObservationIgnored private var lastThere: Double?
    /// For how many seconds something has been on its way.
    @ObservationIgnored private var openingSeconds = 0.0
    /// When somebody last went to another place.
    @ObservationIgnored private var wentAt = -Double.infinity
    /// What the rules for them said last, whatever else asked for the connection.
    @ObservationIgnored private var isShort = false
    /// The error isn't about what's on, which may go on.
    @ObservationIgnored private var isElsewhere = false
    private var beats = 0
    @ObservationIgnored private var beatTask: Task<Void, Never>?
    @ObservationIgnored private var lastBeat = 0.0
    /// The first frame is up.
    private(set) var hasStarted = false
    /// The player shows a picture of what was chosen.
    var hasPicture: Bool { !showsStaleFrame && player?.hasVideoFrame == true }
    var duration: Double {
        // Another version of the same film can be longer or shorter than the item says.
        if let ticks = source?.runTimeTicks, ticks > 0 { return Double(ticks) / ticksPerSecond }
        if let runtime = item?.runtime, runtime > 0 { return runtime }
        return player?.duration.seconds ?? leaving?.duration ?? 0
    }
    var isBuffering: Bool {
        if airPlay.isActive { return airPlay.isBuffering || sync.isShared && airPlay.isReopeningChannel }
        guard let state = player?.state else { return isPreparing }
        return isPreparing || state == .loading || state == .buffering || state == .seeking
    }
    var volume: Double { player?.volume ?? preferences.volume }
    var isMuted: Bool { player?.isMuted ?? preferences.muted }
    /// Older servers don't list the chapters of audiobooks, but the file has them.
    var chapters: [Chapter] {
        if let listed = item?.chapters, !listed.isEmpty { return listed }
        if item == nil, let leaving { return leaving.chapters }
        guard isAudio, !showsStaleFrame else { return [] }
        return player?.mediaInformation.chapters.map { Chapter(startPositionTicks: Int64($0.startTime.seconds * ticksPerSecond), name: $0.title) } ?? []
    }
    var chapterIndex: Int? { chapters.lastIndex { $0.start <= position + 0.25 } }
    var hasNext: Bool { index + 1 < queue.count || repeatMode == .all }
    var hasPrevious: Bool { index > 0 }
    var nextEntry: QueueEntry? { index + 1 < queue.count ? queue[index + 1] : nil }
    var isInPictureInPicture: Bool { player?.pictureInPicture.isActive ?? false }
    var isEnteringPictureInPicture: Bool { player?.pictureInPicture.isTransitioning ?? false }
    /// A video goes on while the app isn't on the screen.
    var playsOutside: Bool { isVideo && !isPaused && !isRecovering && !asksStillWatching && (error == nil || goesOn) && (airPlay.isActive || isInPictureInPicture || isEnteringPictureInPicture) }

    /// The intro, recap or credits under the playhead that should offer a skip button.
    private(set) var currentSegment: Segment?
    /// Whether to show the next episode over the credits.
    private(set) var showsUpNext = false

    private func findSegment(at time: Double) -> Segment? {
        segments.first { segment in
            time >= segment.start && time < segment.end - 1 && preferences.segmentActions[segment.type ?? ""] == .ask && !wasOver(segment)
        }
    }

    /// Whether an intro was over at the saved place already, which a film can start a little before.
    private func wasOver(_ segment: Segment) -> Bool { seeks == resumed.seeks && segment.end <= resumed.place }

    private func isUpNext(at time: Double) -> Bool {
        guard isVideo, !dismissedUpNext, preferences.playNext, let next = nextEntry, next.item.type == "Episode", duration > 300 else { return false }
        let left = duration - time
        if let credits = segments.last(where: { $0.type == "Outro" }) { return time >= credits.start && left > 0 }
        return left > 0 && left <= (duration > 2400 ? 40 : 30)
    }

    /// Moves the interface on. Each value is only set when it changes, so that nothing redraws for no reason.
    private func beat() {
        settle()
        let time = position
        if !airPlay.isActive, !showsStaleFrame { reserve?.note(place: aim?.time ?? time, speed: speed, isPlaying: !isPaused, isArriving: aim != nil || !hasPicture || resumed.early) }
        if time != lastBeat { lastBeat = time; beats &+= 1 }
        followSong(at: time)
        // Nothing is offered over an error.
        let segment = showsStaleFrame || error != nil ? nil : findSegment(at: time), upNext = error == nil && isUpNext(at: time)
        if segment != currentSegment { currentSegment = segment }
        if upNext != showsUpNext {
            showsUpNext = upNext
            if upNext, let next = nextEntry?.item { getReady(for: next, opens: !isInPictureInPicture, afterThis: true) }
        }
        // Once this video has plenty buffered, warm the next episode's metadata and first bytes so Next is instant.
        if isVideo, hasStarted, !isPreparing, !airPlay.isActive, !sync.isActive, error == nil, stored > 20,
           let next = nextEntry?.item, next.isVideo, prefetchedNextID != next.id {
            prefetchedNextID = next.id
            getReady(for: next, opens: false, afterThis: true, warmBytes: !isMetered)
        }
        noteStarted()
    }

    /// Marks playback as started as soon as the first frame or audio playback arrives, without waiting for the periodic beat.
    private func noteStarted() {
        guard lookedUp == nil else { return }
        let time = position
        // The clock stands at the right place well before there's anything to see.
        let started = isVideo && !airPlay.isActive
            ? (hasPicture && aim == nil)
            : (time > 0 || (!airPlay.isActive && !isPaused && player?.state == .playing && player?.isPlaybackReady == true))
        if !hasStarted, started {
            hasStarted = true
            if isPreparing, !airPlay.isActive { isPreparing = false }
            Stopwatch.note("first picture")
            // When the player has to open the film again by itself, as for another window, it goes on at the exact place.
            player?.setProperty("hr-seek", to: "default")
            // Replenish the warm idle player after playback is safely running.
            warmSpare(after: 1.5)
        }
        // The player says where the picture really is a moment after it's there.
        if hasStarted, resumed.early, abs(time - resumed.place) > 0.05 {
            resumed.early = false
            // Some films have key frames a minute apart, and nobody wants to see that much again. A group waits until everyone is at the same place.
            if seeks == resumed.seeks, resumed.place - time > (sync.isActive ? 0.3 : 15) {
                applySeek(resumed.place)
                // Nobody has moved the film by that, so a newer place from the server still counts.
                seeks -= 1
            }
        }
    }

    /// The picture for what's playing: the one saved with a download when the server can't be reached.
    func cover(of item: Item, width: Int) -> URL? {
        if isOffline, let saved = Downloads.shared.picture(for: item.id) { return saved }
        return client.flatMap { Artwork.poster(item, client: $0, width: width) }
    }

    // MARK: Starting playback

    /// Plays an item. Folders play their contents, and an episode queues the rest of its series.
    func play(_ item: Item, from position: Double? = nil, source: String? = nil, audio: Int? = nil, subtitle: Int? = nil, shuffled: Bool = false) {
        guard let client else { return }
        Stopwatch.begin("play")
        // For a series whose fresh detail page already knows the next episode, start that episode right away and widen the series queue in the background.
        let detailKey = "detail/\(client.userID)\(item.id)"
        let quickTarget: Item = if !shuffled, !sync.isActive, item.type == "Series",
                                   PageStore.shared.isFresh(detailKey, within: 300),
                                   let upNext = PageStore.shared.value(detailKey, as: DetailData.self)?.upNext {
            upNext
        } else {
            item
        }
        let downloaded = Downloads.shared.companions(of: quickTarget)
        if !shuffled, !sync.isActive, !airPlay.isActive, !isInPictureInPicture, source == nil, audio == nil, subtitle == nil {
            let immediateQueue: ([Item], Int)? = if !downloaded.isEmpty {
                (downloaded, downloaded.firstIndex { $0.id == quickTarget.id } ?? 0)
            } else if let known = readiness(for: quickTarget)?.resolvedQueue {
                known
            } else {
                QueueBuilder.alone(quickTarget)
            }
            if let (list, start) = immediateQueue, list.indices.contains(start),
               tryFastAdopt(list, at: start, position: position, widenFor: Self.needsWidening(quickTarget) && readiness(for: quickTarget)?.resolvedQueue == nil ? quickTarget : nil) {
                return
            }
        }
        let generation = select(quickTarget.id)
        let isMusic = quickTarget.isAudio || ["MusicAlbum", "MusicArtist", "MusicGenre"].contains(quickTarget.type ?? "") || quickTarget.collectionType == "music"
        if !isMusic { beginPreparing(quickTarget) }
        let again = {
            let (paused, picked) = (self.isMeantToPause, self.pickedAt)
            self.play(item, from: position, source: source, audio: audio, subtitle: subtitle, shuffled: shuffled)
            (self.isMeantToPause, self.pickedAt) = (paused, picked)
        }
        loadTask = Task {
            do {
                Stopwatch.note("known: \(readiness(for: quickTarget) != nil), player: \(String(describing: readiness(for: quickTarget)?.player?.state))")
                let ready = shuffled ? nil : readiness(for: quickTarget)
                let (items, start, widenFor): ([Item], Int, Item?)
                if !sync.isActive, !shuffled, !downloaded.isEmpty {
                    (items, start, widenFor) = (downloaded, downloaded.firstIndex { $0.id == quickTarget.id } ?? 0, Self.needsWidening(quickTarget) ? quickTarget : nil)
                } else if !sync.isActive, !shuffled, let known = ready?.resolvedQueue {
                    (items, start, widenFor) = (known.0, known.1, nil)
                } else if !sync.isActive, !shuffled, let alone = QueueBuilder.alone(quickTarget) {
                    (items, start, widenFor) = (alone.0, alone.1, Self.needsWidening(quickTarget) ? quickTarget : nil)
                } else {
                    var (built, builtStart) = try await buildQueue(for: item, shuffled: shuffled)
                    guard generation == loadGeneration, !Task.isCancelled else { return }
                    if shuffled { builtStart = 0 }
                    (items, start, widenFor) = (built, builtStart, nil)
                }
                guard generation == loadGeneration, !Task.isCancelled else { return }
                guard !items.isEmpty else { throw JellyfinError.server(0, "There's nothing to play here.") }
                try await begin(items, at: start, position: position, source: source, audio: audio, subtitle: subtitle, shuffled: shuffled, again: again, widenFor: widenFor, knownQueue: ready?.queue)
            } catch is CancellationError {
            } catch {
                guard generation == loadGeneration else { return }
                // Music is looked up while something else is on, which isn't touched when nothing comes of it.
                let isAside = isMusic && isActive && !isPreparing && !showsStaleFrame
                // A group goes on without this device, or this would be picked again whenever someone there presses Play. On a receiver the last one stops as it did here.
                if !isAside { sync.stepAway(); airPlay.halt() }
                fail(error, at: position, again: again, isAside: isAside)
            }
        }
    }

    private static func needsWidening(_ item: Item) -> Bool {
        if item.type == "Episode", item.seriesId != nil { return true }
        if item.isChannel || item.isProgram { return true }
        if (item.type == "Movie" || item.type == "Video"), (item.partCount ?? 1) > 1 { return true }
        return false
    }

    /// Widens a single-item or offline-companions queue in the background once playback is already under way.
    private func startWidening(for item: Item, anchorID: UUID, initialCount: Int, knownQueue: Task<([Item], Int), any Error>?) {
        widenTask?.cancel()
        let base = client?.base
        widenTask = Task { [weak self] in
            guard let self else { return }
            let built: ([Item], Int)? = try? await self.ask { client in
                if let knownQueue, client.base == base { do { return try await knownQueue.value } catch is CancellationError {} }
                return try await QueueBuilder(client: client).build(for: item)
            }
            guard !Task.isCancelled, let (items, newStart) = built, items.indices.contains(newStart),
                  !self.sync.isActive, !self.isShuffled, self.queue.count == initialCount,
                  let anchorIndex = self.queue.firstIndex(where: { $0.id == anchorID }),
                  let currentID = self.entry?.id else { return }
            let leadingIntros = self.queue[..<anchorIndex].filter(\.isIntro)
            var existingByItem: [String: [QueueEntry]] = [:]
            for existing in self.queue where !existing.isIntro && existing.id != anchorID {
                existingByItem[existing.item.id, default: []].append(existing)
            }
            var widened = items.enumerated().map { offset, entryItem in
                if offset == newStart { return self.queue[anchorIndex] }
                if existingByItem[entryItem.id]?.isEmpty == false { return existingByItem[entryItem.id]!.removeFirst() }
                return QueueEntry(item: entryItem)
            }
            self.originalOrder = widened
            widened.insert(contentsOf: leadingIntros, at: newStart)
            guard let newIndex = widened.firstIndex(where: { $0.id == currentID }) else { return }
            self.queue = widened
            self.index = newIndex
        }
    }

    /// Something downloaded plays without the server, followed by whatever else of the show or album is on this device. An episode or a channel plays without the rest.
    private func buildQueue(for item: Item, shuffled: Bool) async throws -> ([Item], Int) {
        let downloaded = Downloads.shared.companions(of: item)
        // What was asked ahead of time counts as this address's answer, also when that's an error. It's only asked again if that was broken off.
        let known = shuffled ? nil : readiness(for: item)?.queue, base = client?.base
        let build: @MainActor @Sendable () async throws -> ([Item], Int) = {
            try await self.ask { client in
                if let known, client.base == base { do { return try await known.value } catch is CancellationError {} }
                return try await QueueBuilder(client: client).build(for: item, shuffled: shuffled)
            }
        }
        do {
            return downloaded.isEmpty ? try await build() : try await within(seconds: 4, build)
        } catch let error where !(error is CancellationError) {
            if !downloaded.isEmpty { return (downloaded, downloaded.firstIndex { $0.id == item.id } ?? 0) }
            guard let alone = QueueBuilder.alone(item) else { throw error }
            return alone
        }
    }

    /// Plays a list as it stands, such as an album's tracks.
    func play(_ items: [Item], at start: Int = 0, from position: Double? = nil, shuffled: Bool = false) {
        guard client != nil, items.indices.contains(start) else { return }
        if !shuffled, !sync.isActive, !airPlay.isActive, !isInPictureInPicture,
           tryFastAdopt(items, at: start, position: position, widenFor: nil) {
            return
        }
        let generation = select(items[start].id)
        loadTask = Task {
            guard generation == loadGeneration else { return }
            do {
                var list = items
                if shuffled {
                    if start == 0 { list.shuffle() } else { let first = list.remove(at: start); list.shuffle(); list.insert(first, at: 0) }
                }
                try await begin(list, at: shuffled ? 0 : start, position: position, shuffled: shuffled, original: shuffled ? items : nil)
            } catch is CancellationError {
            } catch { if generation == loadGeneration { fail(error.localizedDescription, isAside: isActive && !isPreparing && !showsStaleFrame) } }
        }
    }

    /// Synchronously adopts an already-open player on the click turn so Frame 1 shows the video without a spinner or cover flash.
    private func tryFastAdopt(_ items: [Item], at startIndex: Int, position requested: Double?, widenFor: Item?) -> Bool {
        guard let client = streamClient ?? client, items.indices.contains(startIndex), source?.requiresClosing != true else { return false }
        let target = items[startIndex]
        guard let ready = readiness(for: target), let readyPlayer = ready.player, readyPlayer.state.error == nil else { return false }
        // Cinema mode needs intros checked before playing a movie from the beginning.
        if preferences.cinemaMode, target.type == "Movie", (requested ?? target.resumePosition) == 0 {
            guard let intros = ready.resolvedIntros, intros.isEmpty else { return false }
        }
        let download = Downloads.shared.file(for: target.id) == nil ? nil : Downloads.shared.entry(for: target.id)
        let cachedDetail = PageStore.shared.value("detail/\(client.userID)\(target.id)", as: DetailData.self)?.item
        let detail = ready.resolvedFull ?? cachedDetail ?? download?.item
        var detailBaseline = target
        let answer = ready.resolvedAnswer
        let chosen: MediaSource
        let playSessionID: String?
        let url: URL
        let method: PlayMethod
        var start: Double
        if let download, let file = Downloads.shared.file(for: target.id), let localSource = download.kept ?? download.source {
            chosen = localSource
            playSessionID = answer?.info.playSessionId
            url = file
            method = .direct
            let saved = download.place.map { $0.isFinished ? 0 : $0.seconds } ?? max(target.resumePosition, download.item.resumePosition)
            start = requested ?? max(0, saved - Double(preferences.resumeRewind))
        } else if let answer, let first = answer.info.mediaSources?.first,
                  case let (stream, playMethod)? = try? streamURL(client, item: target, source: first, session: answer.info.playSessionId) {
            chosen = first
            playSessionID = answer.info.playSessionId
            url = stream
            method = playMethod
            start = requested ?? target.resumePosition
            if requested == nil, !target.isChannel, let detail, hasMoved(target, to: detail) {
                start = detail.resumePosition
                detailBaseline = detail
            }
            if requested == nil, start > 0 { start = max(0, start - Double(preferences.resumeRewind)) }
            if target.isChannel { start = 0 }
        } else {
            return false
        }
        let isSaved = requested == nil
        let isEarly = isSaved && start > 0 && target.isVideo && method == .direct && !url.isFileURL && startsEarly
        let config = configuration(for: chosen, client: client)
        guard let opened = ready.takePlayer(config, source: chosen.id, at: start, allowingEarly: isEarly) else { return false }

        // Everything matches — commit playback synchronously on this runloop turn.
        cancelSelection()
        widenTask?.cancel()
        reportStop()
        loadGeneration += 1
        let generation = loadGeneration
        let entries = items.map { QueueEntry(item: $0) }
        originalOrder = entries
        isShuffled = false
        queue = entries
        index = startIndex
        autoplayed = 0
        userTracks = nil
        failedBefore = nil
        error = nil
        lookedUp = nil
        isMeantToPause = false
        pickedAt = Moment()
        asksStillWatching = false
        tracksApplied = false
        captions = TextSubtitleSnapshot()
        fallback = .none
        lookTask?.cancel()
        glide.reset()
        reserve?.look(at: nil)
        currentSegment = nil
        showsUpNext = false
        hasStarted = false
        segments = []
        previews = nil
        lyrics = nil
        skipped = []
        dismissedUpNext = false
        brokeOffAt = nil
        shunned = nil
        secondSubtitleIndex = nil
        audioDelay = 0
        subtitleDelay = 0
        prefetchedNextID = nil
        opening = nil
        openingSeconds = 0

        item = detail ?? target
        let fullForExtras: Task<Item?, Never>
        if ready.resolvedFull == nil {
            let known = ready.full
            let fullTask: Task<Item?, Never> = Task {
                if let resolved = await known?.value { return resolved }
                guard generation == self.loadGeneration else { return nil }
                return try? await self.ask { try await $0.item(target.id) }
            }
            addDetails(from: fullTask, to: detailBaseline, generation: generation, moves: requested == nil && !target.isChannel)
            fullForExtras = fullTask
        } else {
            fullForExtras = ready.full ?? Task { ready.resolvedFull }
        }
        source = chosen
        isOffline = false
        isConverted = download?.size != nil
        isStreaming = !url.isFileURL
        (channel, receiver, converted) = (.init(), .init(), .init())
        self.method = method
        playSession = playSessionID
        chooseTracks(in: chosen, audio: nil, subtitle: nil)
        reportedStart = false
        lastPosition = start
        resumed = (isSaved ? start : 0, seeks, isEarly, 0)
        aim = nil
        lastLook = -Double.infinity
        wentAt = -Double.infinity
        owed = 0
        lastSkip = 0
        clock = .now

        let last = reserve
        adopt(opened, source: chosen)
        shownSubtitle = ready.subtitle
        keepReserve(for: target, source: chosen, url: url, method: method, start: start, from: ready)
        openedID = target.id
        applySound()
        isRecovering = false
        openedAt = .now
        opening = download == nil && reserve == nil ? (client, generation) : nil
        if target.isAudio {
            if showsPlayer { showsPlayer = false }
        } else {
            showsPlayer = true
        }
        setCache(of: opened, isAhead: false, hasReserve: reserve != nil)
        #if os(iOS)
        opened.setProperty("ao", to: Self.speaker)
        #endif
        let readyNow = opened.state == .paused || opened.state == .ready || opened.state == .playing || opened.hasVideoFrame
        isPreparing = !readyNow
        opened.play()
        opened.setPlaybackRate(isLive ? 1 : effectiveSpeed)
        applyTracksIfReady()
        noteStarted()
        if !reportedStart, readyNow { reportStart() }
        if let last, last !== reserve { last.discard() }
        let knownQueue = ready.queue
        ready.full = nil
        dropReadiness(all: true)
        following = nil
        startTicking()
        keepAwake()
        nowPlaying.itemChanged()
        loadExtras(target, full: fullForExtras, generation: generation)
        if let widenFor, let anchorID = entry?.id {
            startWidening(for: widenFor, anchorID: anchorID, initialCount: queue.count, knownQueue: knownQueue)
        }
        if let download { syncDownloadPlayback(target, download: download, start: start, audio: nil, subtitle: nil, generation: generation) }
        Stopwatch.note("fast adopted")
        return true
    }

    /// Picture in picture leaves the app free for browsing, and coming back from it opens the player.
    func togglePictureInPicture() {
        player?.pictureInPicture.toggle()
    }

    func pictureInPictureChanged(_ isOn: Bool) {
        guard isActive, isVideo else { return }
        // On iPhone and iPad the way back opens the player first, so a small window that's gone without it was closed with its own button.
        if !isOn, !Platform.isMac, !showsPlayer, player?.pictureInPicture.lastError == nil { return stop() }
        // The app draws plain subtitles over its own window only, so the small one needs mpv's.
        player?.setTextSubtitleInterceptionEnabled(!isOn || !canDrawSubtitles)
        showsPlayer = !isOn
    }

    /// On iPhone and iPad mpv can fail to draw subtitles into a picture that doesn't say what its colours are, which would end the video.
    private var canDrawSubtitles: Bool { Platform.isMac || source?.video?.colorTransfer != nil }

    /// Leaving the app carries any video on in the small window. Its subtitles are only drawn into the picture there, because doing that
    /// for a whole film on the big screen takes more than a phone can keep up with.
    private func prepareSmallWindow(of player: MPVPlayer? = nil) {
        guard let small = (player ?? self.player)?.pictureInPicture else { return }
        let composes = canDrawSubtitles && (subtitleIndex != nil || secondSubtitleIndex != nil)
        if small.composesSubtitles != composes { small.composesSubtitles = composes }
        if !small.allowsAutomaticStartFromInline { small.allowsAutomaticStartFromInline = true }
    }

    /// The app is leaving the screen, or is back.
    func leaving(_ isLeaving: Bool) {
        if isLeaving, !carriesOn { carriesOn = showsPlayer && isVideo }
        guard let small = player?.pictureInPicture, isVideo || !isLeaving, small.isAboutToStart != isLeaving else { return }
        small.isAboutToStart = isLeaving
    }

    /// A video that went into the small window because the app was left fills the screen again when it's back.
    func cameBack() {
        if carriesOn, isInPictureInPicture { showsPlayer = true; player?.pictureInPicture.stop() }
        carriesOn = false
    }

    /// Whether the app was left in the middle of a video.
    @ObservationIgnored var carriesOn = false

    private func cancelSelection() {
        if groupPick?.load == loadGeneration, let request = groupPick?.request { sync.endQueueRequest(request) }
        loadGeneration += 1
        loadTask?.cancel()
    }

    private func select(_ id: String) -> Int {
        cancelSelection()
        groupPick = sync.isActive ? (loadGeneration, nil) : nil
        lookUp(id)
        return loadGeneration
    }

    func cancelGroupSelection() {
        guard groupPick?.load == loadGeneration, isLookingUp || startOver != nil else { return }
        if isPreparing || !isActive { return stop() }
        // Music can be picked while the previous item keeps playing.
        cancelSelection()
        lookedUp = nil
        restoreCurrentItem()
    }

    private func lookUp(_ id: String, paused: Bool = false, since picked: Moment = Moment()) {
        if let error { failedBefore = (error, retrySelection) }
        error = nil
        lookedUp = id
        isMeantToPause = paused
        pickedAt = picked
        // How long the last one took says nothing about this one.
        openedAt = nil
    }

    private func beginPreparing(_ item: Item) {
        // Where the last one was left. That no longer shows once this one is being prepared.
        if openedID != nil, openedID != item.id {
            notePlace()
            player?.pause()
            (currentSegment, showsUpNext) = (nil, false)
        }
        isPreparing = true
        openingSeconds = 0
        showsPlayer = true
        if isInPictureInPicture { player?.pictureInPicture.stop() }
        if entry?.item.id != item.id, item.isVideo || item.isChannel { self.item = item }
        checkConnection()
    }

    private func begin(_ items: [Item], at start: Int, position: Double?, source: String? = nil, audio: Int? = nil, subtitle: Int? = nil,
                       shuffled: Bool = false, original: [Item]? = nil, again: (() -> Void)? = nil, widenFor: Item? = nil, knownQueue: Task<([Item], Int), any Error>? = nil) async throws {
        // Closing a session also ends a live stream or a transcode. Keep it until the group accepts the change.
        if isPreparing || !sync.isActive { reportStop() }
        let generation = loadGeneration
        var entries = items.map { QueueEntry(item: $0) }
        let anchorID = entries[start].id
        // A song that's in the list twice has an entry for each time.
        var left = Dictionary(grouping: entries.reversed(), by: \.item.id)
        let order = original.map { $0.compactMap { left[$0.id]?.popLast() } } ?? entries
        var first = start
        if preferences.cinemaMode, client != nil, entries[start].item.type == "Movie", (position ?? entries[start].item.resumePosition) == 0 {
            let known = await readiness(for: entries[start].item)?.intros?.value, id = entries[start].item.id
            let intros = if let known { known } else { (try? await ask { try await $0.intros(id) }) ?? [] }
            // Closed or replaced while it waited.
            try Task.checkCancellation()
            guard generation == loadGeneration else { return }
            entries.insert(contentsOf: intros.map { QueueEntry(item: $0, isIntro: true) }, at: start)
            first = start
        }
        // A receiver may have shown another one, and this one's file isn't among that one's. In a group music leaves what's on alone.
        if isPreparing || !sync.isActive, entry?.item.id != entries[first].item.id { self.source = nil }
        if sync.isActive {
            let ids = entries.map(\.item.id), place = position ?? entries[first].item.resumePosition
            let request = UUID()
            groupPick = (generation, request)
            try await ask { _ in
                guard self.loadGeneration == generation, self.sync.isActive else { return }
                try await self.sync.setQueue(ids, at: first, position: place, request: request)
            }
            checkConnection()
            let answered = try await sync.waitForQueue(request)
            guard generation == loadGeneration else { return }
            if !answered {
                let text = "The group can't play this."
                guard isPreparing, sync.canGoBack else { throw JellyfinError.server(0, text) }
                message = text
                return await sync.goBack()
            }
            // Moving to another address ends the group on this device, and then this plays here alone.
            if sync.isActive { return }
        }
        originalOrder = order
        isShuffled = shuffled
        queue = entries
        autoplayed = 0
        userTracks = nil
        if let widenFor, !sync.isActive, !shuffled, entries.indices.contains(first) {
            startWidening(for: widenFor, anchorID: anchorID, initialCount: entries.count, knownQueue: knownQueue)
        }
        await load(first, position: position, source: source, audio: audio, subtitle: subtitle, paused: isMeantToPause, since: pickedAt, again: again)
    }

    /// Replaces the queue without changing what's playing, for SyncPlay.
    func replaceQueue(_ items: [Item], at newIndex: Int, position: Double, paused: Bool) async {
        let wanted = items[safe: newIndex]?.id
        // The group still has this channel open here. Only the receiver needs another tuner.
        if sync.isShared, isLive, entry?.item.id == wanted, item?.id == wanted, openedID == wanted,
           player?.state.isTerminal == false, let retrySelection, retrySelection.receiverOnly {
            updateQueue(items, at: newIndex)
            isMeantToPause = paused
            return retrySelection.ask()
        }
        // Somebody may have picked a show that starts with the episode that's already open.
        let sameItem = entry?.item.id == wanted && item?.id == wanted && source != nil && (airPlay.isActive || player?.state.isTerminal == false)
            && error == nil && (lookedUp == nil || pickedForGroup)
        if !sameItem { reportStop() }
        updateQueue(items, at: newIndex)
        guard sameItem else { return await load(newIndex, position: position, paused: paused) }
        // The show that was picked goes on with the episode that's open already, which has long said that it paused.
        if pickedForGroup {
            // The queue can arrive before the request returns. It has already taken effect.
            cancelSelection()
            lookedUp = nil
            applyTracksIfReady()
            isPreparing = !tracksApplied
        }
        if paused { applyPause() }
        // One that's still opening gives the place it was asked for, and may start a little before that.
        if resumed.early || abs(syncPosition - position) > 0.025 { applySeek(position) }
    }

    /// Changes what comes before and after without touching what's playing.
    func updateQueue(_ items: [Item], at newIndex: Int) {
        queue = items.map { QueueEntry(item: $0) }
        originalOrder = queue
        index = newIndex
    }

    /// Opens the item at an index in the queue.
    /// - Parameter picked: when it was asked for, if it has been on its way since.
    /// - Parameter unlessItPlays: leaves what's open alone if it has begun by the time this could be opened.
    /// - Parameter again: asks for all of it once more if this fails, when more than this item was asked for.
    func load(_ newIndex: Int, position requested: Double? = nil, source sourceID: String? = nil, audio: Int? = nil, subtitle: Int? = nil,
              paused: Bool = false, since picked: Moment = Moment(), keepsFallback: Bool = false, unlessItPlays: Bool = false, again: (() -> Void)? = nil) async {
        guard client != nil, queue.indices.contains(newIndex) else { lookedUp = nil; return }
        loadGeneration += 1
        let generation = loadGeneration
        let target = queue[newIndex].item
        // A receiver plays things that never open here, so what's open and what's on can be two.
        let changesItem = newIndex != index || openedID != target.id || item?.id != target.id || source == nil, seeksBefore = seeks
        index = newIndex
        let before = (audio: audioIndex, subtitle: subtitleIndex)
        isPreparing = true
        openingSeconds = 0
        lookUp(target.id, paused: paused, since: picked)
        // What's open may still begin, and then what the player says is about this.
        if unlessItPlays { lookedUp = nil }
        if !changesItem, player?.state.isTerminal == true, let requested { lastPosition = requested }
        failedBefore = nil
        asksStillWatching = false
        tracksApplied = false
        var left: (source: MediaSource, at: JellyfinClient)?
        captions = TextSubtitleSnapshot()
        if !keepsFallback { fallback = .none }
        if changesItem {
            // Otherwise the last item plays on behind this one, and closes the player when it ends.
            player?.pause()
            lookTask?.cancel()
            glide.reset()
            reserve?.look(at: nil)
            currentSegment = nil
            showsUpNext = false
            hasStarted = false
            resumed.place = 0
            segments = []
            previews = nil
            lyrics = nil
            skipped = []
            dismissedUpNext = false
            brokeOffAt = nil
            shunned = nil
            secondSubtitleIndex = nil
            audioDelay = 0
            subtitleDelay = 0
            prefetchedNextID = nil
            // The receiver still shows what was on before, and where that is says nothing about this one.
            airPlay.expect(at: requested ?? target.resumePosition, paused: paused)
            // A channel that only the receiver had is opened again without anybody having closed it.
            if let opening, let source, source.requiresClosing == true { left = (source, opening.at) }
            opening = nil
            item = target
            source = nil
        } else if airPlay.isHalted {
            // It's on its way again, and can be paused until then.
            airPlay.expect(at: requested ?? airPlay.position, paused: paused)
        }
        if target.isAudio {
            if showsPlayer { showsPlayer = false }
            if isInPictureInPicture { player?.pictureInPicture.stop() }
        } else if !isInPictureInPicture { showsPlayer = true }
        updateAwake()
        checkConnection()

        do {
            if let left {
                // There may be only one tuner, so this one has to be free first.
                await Task { await close(left.source, at: left.at) }.value
                guard generation == loadGeneration else { return }
            }
            // The device has slept since. The next day nobody expects this to start by itself, but it may open paused.
            let tooLate = JellyfinError.server(0, "This was picked a while ago.")
            if isLongAgo, !paused { throw tooLate }
            // What was looked up ahead of time still holds, as long as nothing in particular is asked for.
            let ready = sourceID == nil && audio == nil && subtitle == nil && bitrateLimit == nil && fallback == .none && changesItem ? readiness(for: target) : nil
            let answer = await ready?.answer?.value
            guard generation == loadGeneration else { return }
            var start = requested ?? target.resumePosition
            if requested == nil, start > 0 { start = max(0, start - Double(preferences.resumeRewind)) }
            if target.isChannel { start = 0 }
            var wanted = sourceID ?? (changesItem ? nil : source?.id)
            // A download is used unless another version or a lower quality was asked for.
            var download = fallback == .transcode || bitrateLimit != nil || Downloads.shared.file(for: target.id) == nil ? nil : Downloads.shared.entry(for: target.id)
            if let version = download?.source?.id { if wanted == nil { wanted = version } else if wanted != version { download = nil } }
            // Lists carry partial items, so fetch the full one in parallel without delaying playback start.
            let known = answer == nil ? nil : ready?.full
            let cachedFull = client.flatMap { PageStore.shared.value("detail/\($0.userID)\(target.id)", as: DetailData.self)?.item }
            var freshFull: Item? = ready?.resolvedFull
            let full: Task<Item?, Never> = Task {
                if let detail = await known?.value { freshFull = detail; return detail }
                guard generation == loadGeneration else { return nil }
                let fetched = try? await ask { try await $0.item(target.id) }
                if let fetched { freshFull = fetched }
                return fetched
            }
            var isOffline = false
            var info: PlaybackInfo
            let isInstantDownload = download != nil && (download?.kept ?? download?.source) != nil
            if let download, isInstantDownload {
                // Local downloaded files open immediately without waiting on the server; session/subtitles sync in the background.
                info = answer?.info ?? PlaybackInfo(mediaSources: (download.kept ?? download.source).map { [$0] })
                let saved = download.place.map { $0.isFinished ? 0 : $0.seconds } ?? max(target.resumePosition, download.item.resumePosition)
                if requested == nil { start = max(0, saved - Double(preferences.resumeRewind)) }
            } else if let answer, download == nil {
                info = answer.info
            } else if let download {
                do {
                    let (source, start) = (wanted, start)
                    info = try await within(seconds: 3) { try await self.askHowToPlay(target, source: source, start: start, audio: audio, subtitle: subtitle) }
                } catch let error where !(error is CancellationError) {
                    full.cancel()
                    isOffline = true
                    info = PlaybackInfo(mediaSources: download.source.map { [$0] })
                    let saved = download.place.map { $0.isFinished ? 0 : $0.seconds } ?? max(target.resumePosition, download.item.resumePosition)
                    if requested == nil { start = max(0, saved - Double(preferences.resumeRewind)) }
                }
            } else {
                info = try await askHowToPlay(target, source: wanted, start: start, audio: audio, subtitle: subtitle)
            }
            if info.errorCode == "NoCompatibleStream", target.isChannel {
                // A server that has just started answers this until it has read its tuner's channels.
                try await Task.sleep(for: .seconds(1))
                info = try await askHowToPlay(target, source: nil, start: start, audio: audio, subtitle: subtitle)
            }
            /// A channel that someone has left by now was opened all the same.
            func isWanted() -> Bool {
                if generation != loadGeneration, let left = info.mediaSources?.first { let client = streamClient; Task { await close(left, at: client) } }
                return generation == loadGeneration
            }
            guard isWanted() else { return }
            if let code = info.errorCode { throw JellyfinError.server(0, Self.describe(code)) }
            guard let chosen = download.flatMap({ $0.size == nil ? nil : $0.kept }) ?? info.mediaSources?.first(where: { $0.id == wanted }) ?? info.mediaSources?.first else {
                throw JellyfinError.server(0, "This item has no playable file.")
            }
            if isOffline || isInstantDownload, let detail = download?.item {
                item = detail
                if isInstantDownload, !isOffline {
                    addDetails(from: full, to: target, generation: generation, moves: requested == nil && !target.isChannel)
                }
            } else if let detail = freshFull {
                item = detail
                if requested == nil, !target.isChannel, hasMoved(target, to: detail) { start = max(0, detail.resumePosition - Double(preferences.resumeRewind)) }
            } else {
                // Never stall playback start waiting for the detail item; show cached detail if present and reconcile when fresh details arrive.
                var baseline = target
                if let cached = cachedFull {
                    item = cached
                    if requested == nil, !target.isChannel, hasMoved(target, to: cached) {
                        start = max(0, cached.resumePosition - Double(preferences.resumeRewind))
                        baseline = cached
                    }
                }
                addDetails(from: full, to: baseline, generation: generation, moves: requested == nil && !target.isChannel)
            }
            guard isWanted(), let client = streamClient else { return }
            // What was open has begun after all. A channel's first stream was closed, though.
            if unlessItPlays, tracksApplied, chosen.requiresClosing != true { return carryOn(with: target, full: full) }
            // Asking for a channel again took a second tuner. The player here keeps its first while a receiver shows the channel, and otherwise goes over to the new one.
            let first = opening != nil && source?.requiresClosing == true ? source : nil, opener = opening?.at, keepsFirst = first != nil && airPlay.isActive
            if keepsFirst, first?.liveStreamId != chosen.liveStreamId {
                // There may be too few for the receiver to get another before this one is free.
                await Task { await close(chosen, at: client) }.value
                guard generation == loadGeneration else { return }
                // We left AirPlay while the spare tuner was closing. The local player can
                // still report its handoff pause even after it was told to play again.
                guard airPlay.isActive else { return reopen(chosen.id, paused: isMeantToPause) }
            }
            // A group starts everyone at once, whatever it said about the last one.
            let paused = changesItem && sync.isActive ? paused : isMeantToPause
            // It may have slept until the answer came. A channel is open by then, and has to be free for whoever tries again.
            if isLongAgo, !paused {
                if !keepsFirst { await close(chosen, at: client) }
                throw tooLate
            }
            // Someone may have picked other tracks while it was being looked up.
            if !changesItem, audioIndex != before.audio || subtitleIndex != before.subtitle {
                if !keepsFirst { await close(chosen, at: client) }
                guard generation == loadGeneration else { return }
                return reload(source: chosen.id)
            }
            let (url, method) = if download != nil, let file = Downloads.shared.file(for: target.id) { (file, PlayMethod.direct) }
                else { try streamURL(client, item: target, source: chosen, session: info.playSessionId) }

            if let first, !keepsFirst, first.liveStreamId != chosen.liveStreamId { Task { await close(first, at: opener) } }
            if source?.id != chosen.id { previews = nil }
            source = chosen
            if keepsFirst {
                source?.liveStreamId = first?.liveStreamId
                source?.requiresClosing = true
            }
            self.isOffline = isOffline
            isConverted = download?.size != nil
            isStreaming = !url.isFileURL
            (channel, receiver, converted) = (.init(), .init(), .init())
            self.method = method
            playSession = info.playSessionId
            chooseTracks(in: chosen, audio: audio, subtitle: subtitle)
            reportedStart = false
            // The same film goes on where somebody went meanwhile. Only a receiver shows another one's place already.
            let isElsewhere = seeks != seeksBefore && (!changesItem || airPlay.isActive), isSaved = requested == nil && !isElsewhere
            if isElsewhere { start = lastPosition }
            lastPosition = start
            let isEarly = isSaved && start > 0 && changesItem && target.isVideo && method == .direct && !url.isFileURL && startsEarly && !airPlay.isActive
            resumed = (isSaved ? start : 0, seeks, isEarly, 0)
            aim = nil
            lastLook = -Double.infinity
            wentAt = -Double.infinity
            owed = 0
            lastSkip = 0
            clock = .now
            lookedUp = nil

            let last = reserve
            if airPlay.isActive {
                // The player here stays open where it was, and still reads from its reserve.
                // Asking for the stream here can already have taken a tuner. Stop must free it even while the receiver waits.
                // One that's kept still belongs to whoever opened it.
                if !keepsFirst { opening = chosen.requiresClosing == true ? (client, generation) : nil }
                let opens = await airPlay.load(item: item ?? target, at: start, paused: paused)
                if !opens || generation != loadGeneration {
                    if opening?.load == generation {
                        opening = nil
                        await Task { await self.close(chosen, at: client) }.value
                    }
                    guard generation == loadGeneration else { return }
                    throw isLongAgo && !isMeantToPause ? tooLate : JellyfinError.server(0, "This can't be opened over AirPlay.")
                }
                isPreparing = false
            } else {
                let configuration = configuration(for: chosen, client: client)
                // What this replaces may have begun after all while it was looked up.
                (isPreparing, tracksApplied) = (true, false)
                // It's already open at the right place, and shows its first picture.
                // The small window can't change players.
                let opened = !isInPictureInPicture ? ready?.takePlayer(configuration, source: chosen.id, at: start, allowingEarly: isEarly) : nil
                // If the same direct file is already open at another position (e.g. "Play from the start"), seek in place instead of tearing down and reopening.
                let seeked = opened == nil && !isInPictureInPicture && method == .direct && !isLive && !sync.isActive
                    ? ready?.takeSeekablePlayer(configuration, source: chosen.id) : nil
                // Even when the file or mode differs, reuse the initialized player so we skip mpv_create/initialize.
                let reused = opened == nil && seeked == nil && !isInPictureInPicture ? ready?.takeReusablePlayer(configuration) : nil
                if let existing = opened ?? seeked ?? reused { adopt(existing, source: chosen) }
                shownSubtitle = opened == nil && seeked == nil ? subtitleIndex : ready?.subtitle
                let player = opened ?? seeked ?? reused ?? preparedPlayer(for: chosen, client: client)
                keepReserve(for: target, source: chosen, url: url, method: method, start: start, from: ready)
                openedID = target.id
                applySound()
                isRecovering = false
                openedAt = .now
                opening = download == nil && reserve == nil ? (client, generation) : nil
                Stopwatch.note(opened == nil && seeked == nil ? "opening" : seeked != nil ? "seeking open" : "was open")
                setCache(of: player, isAhead: false, hasReserve: reserve != nil)
                if opened != nil {
                    keepAwake()
                    #if os(iOS)
                    player.setProperty("ao", to: Self.speaker)
                    #endif
                    if player.state == .paused || player.state == .ready || player.state == .playing || player.hasVideoFrame { isPreparing = false }
                    if !paused { player.play() }
                    applyTracksIfReady()
                    noteStarted()
                    if !reportedStart, !isPreparing { reportStart() }
                } else if let seeked {
                    keepAwake()
                    #if os(iOS)
                    seeked.setProperty("ao", to: Self.speaker)
                    #endif
                    seeked.setProperty("hr-seek", to: resumed.early ? "no" : "default")
                    aim = Aim(time: start, since: Reserve.now)
                    seeked.seek(to: .seconds(start), precision: resumed.early ? .keyframes : .exact)
                    if !paused { seeked.play() }
                    applyTracksIfReady()
                } else {
                    #if os(iOS)
                    if reused != nil { player.setProperty("ao", to: Self.speaker) }
                    #endif
                    player.setProperty("hr-seek", to: resumed.early ? "no" : "default")
                    // When a converted stream can't be opened, mpv would otherwise read its playlist as a list of files and try each in turn.
                    player.setProperty("demuxer", to: url.pathExtension == "m3u8" ? "+lavf" : "")
                    player.load(reserve?.source(for: .film, name: "film" + chosen.fileExtension) ?? .init(url: url), playAutomatically: !paused, startTime: .seconds(start))
                    // Only the file itself has the tracks that the server lists. A converted stream has one, and what was wanted of the last file would leave it silent.
                    let hasThemAll = target.isVideo && !isLive && method == .direct
                    name(hasThemAll ? (audioIndex, subtitleIndex) : (nil, nil), of: chosen, to: player)
                }
                player.setPlaybackRate(isLive ? 1 : effectiveSpeed)
            }
            // Only now, as nothing reads from it any more.
            if let last, last !== reserve { last.discard() }
            // This one's details may still be on their way, and are wanted.
            ready?.full = nil
            dropReadiness(all: true)
            following = nil
            startTicking()
            keepAwake()
            nowPlaying.itemChanged()
            loadExtras(target, full: full, generation: generation)
            if let download, isInstantDownload { syncDownloadPlayback(target, download: download, start: start, audio: audio, subtitle: subtitle, generation: generation) }
        } catch is CancellationError {
        } catch {
            guard generation == loadGeneration else { return }
            if unlessItPlays, tracksApplied { return carryOn(with: target) }
            airPlay.halt()
            fail(error, at: requested, again: again ?? {
                // Someone may have gone elsewhere or picked other tracks since, also while the error was there.
                let place = self.seeks == seeksBefore ? requested : self.lastPosition
                let tracks: (Int?, Int?) = changesItem || (self.audioIndex, self.subtitleIndex) == before ? (audio, subtitle) : (self.audioIndex, self.subtitleIndex ?? -1)
                Task { await self.load(self.index, position: place, source: sourceID, audio: tracks.0, subtitle: tracks.1,
                                      paused: self.isMeantToPause, since: self.pickedAt, keepsFallback: keepsFallback) }
            }, unlessItPlays: unlessItPlays)
        }
    }

    /// Whether a film that was left in the middle goes on from the key frame before that place. The exact place can only be shown once everything
    /// in between has been fetched as well, up to ten seconds of film. At home that takes no time.
    private var startsEarly: Bool { !isAtHome || isMetered }

    /// Whether the server knows of a newer place than the one in the list that was played from, because it was watched elsewhere since.
    private func hasMoved(_ listed: Item, to current: Item) -> Bool {
        guard let known = listed.userData else { return true }
        // What was only just closed here may not have reached the server yet.
        if let stopped, stopped.id == listed.id, Date().timeIntervalSince(stopped.date) < 15 { return false }
        func date(_ data: UserData?) -> Date { data?.lastPlayedDate.flatMap(parseDate) ?? .distantPast }
        return date(current.userData) > date(known)
    }

    /// What a task comes up with, or nothing when that takes too long. The task itself carries on.
    static func value<Value: Sendable>(of task: Task<Value?, Never>, within seconds: Double) async -> Value? {
        await withCheckedContinuation { continuation in
            var isAnswered = false
            func answer(_ value: Value?) { if !isAnswered { isAnswered = true; continuation.resume(returning: value) } }
            Task { @MainActor in answer(await task.value) }
            Task { @MainActor in try? await Task.sleep(for: .seconds(seconds)); answer(nil) }
        }
    }

    /// The clock for late playback details.
    @ObservationIgnored var detailTime: () -> Date = { Date() }

    /// Syncs a local download's playback session with the server in the background without blocking startup.
    private func syncDownloadPlayback(_ target: Item, download: Downloads.Entry, start: Double, audio: Int?, subtitle: Int?, generation: Int) {
        guard client != nil else { isOffline = true; return }
        let audioPicksBefore = audioPicks, subtitlePicksBefore = subtitlePicks
        Task { [weak self] in
            guard let self else { return }
            do {
                let info = try await within(seconds: 3) { try await self.askHowToPlay(target, source: download.source?.id, start: start, audio: audio, subtitle: subtitle) }
                guard generation == self.loadGeneration else { return }
                if let session = info.playSessionId, self.playSession == nil { self.playSession = session }
                if download.size == nil, let fresh = info.mediaSources?.first(where: { $0.id == self.source?.id }) ?? info.mediaSources?.first {
                    self.source = fresh
                    let keepAudio = audio ?? (self.audioPicks != audioPicksBefore ? self.audioIndex : nil)
                    let keepSubtitle = subtitle ?? (self.subtitlePicks != subtitlePicksBefore ? (self.subtitleIndex ?? -1) : nil)
                    let resolved = Self.tracks(in: fresh, audio: keepAudio, subtitle: keepSubtitle, like: self.userTracks)
                    let audioMoved = resolved.audio != self.audioIndex
                    let subMoved = resolved.subtitle != self.subtitleIndex
                    if audioMoved { self.audioIndex = resolved.audio }
                    if subMoved { self.subtitleIndex = resolved.subtitle }
                    if audioMoved || subMoved {
                        if self.airPlay.isActive {
                            self.reload()
                        } else {
                            if audioMoved, self.tracksApplied, self.method == .direct, let id = self.trackID(for: resolved.audio, type: .audio) {
                                self.player?.selectTrack(id)
                            }
                            if subMoved, self.tracksApplied {
                                self.applySubtitle(resolved.subtitle, role: .primary)
                            }
                            if !self.tracksApplied, let player = self.player, !self.isLive, self.method == .direct {
                                self.name((self.audioIndex, self.subtitleIndex), of: fresh, to: player)
                            }
                            self.report()
                        }
                    }
                }
            } catch let error where !(error is CancellationError) {
                guard generation == self.loadGeneration else { return }
                self.isOffline = true
            }
        }
    }

    /// Chapters and the rest, once they're in. A place that turns out to be old by then is put right.
    private func addDetails(from full: Task<Item?, Never>, to target: Item, generation: Int, moves: Bool) {
        let asked = detailTime(), before = seeks
        Task {
            guard let detail = await full.value, generation == loadGeneration else { return }
            item = detail
            nowPlaying.itemChanged()
            // Whoever has moved the film meanwhile knows better.
            if moves, seeks == before, detailTime().timeIntervalSince(asked) < 5, hasMoved(target, to: detail) { applySeek(max(0, detail.resumePosition - Double(preferences.resumeRewind))) }
        }
    }

    /// The address that was left was only slow, and what was open there has begun. So nothing is opened again.
    private func carryOn(with target: Item, full: Task<Item?, Never> = Task { nil }) {
        (retrySelection, startOver) = (nil, nil)
        openedAt = .now
        loadExtras(target, full: full, generation: loadGeneration)
    }

    private func loadExtras(_ target: Item, full: Task<Item?, Never>, generation: Int) {
        Task {
            if target.isVideo {
                let found = try? await ask({ try await $0.segments(target.id) }, first: standIn)
                if let found, generation == loadGeneration { segments = found }
            }
        }
        Task {
            if target.isAudio {
                let found = try? await ask({ try await $0.lyrics(target.id) }, first: standIn)
                if let found, generation == loadGeneration { lyrics = found }
            } else {
                // The film itself comes first: nothing else is read until it's playing and past startup.
                for _ in 0 ..< 100 where !hasStarted && generation == loadGeneration { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(1500))
                guard generation == loadGeneration else { return }
                _ = await full.value
                guard generation == loadGeneration, let client = streamClient, let item, let source else { return }
                let images = await PreviewImages.make(client: client, item: item, source: source, file: previewFile(client, item: target, source: source))
                guard generation == loadGeneration else { return }
                previews = images
                fillPreviews()
            }
        }
    }

    /// Gets pictures along the timeline ahead of time, but only while that costs the film nothing: once enough of it is buffered.
    private func fillPreviews() {
        let isHere = item.map { Downloads.shared.file(for: $0.id) != nil } ?? false, areGrabbed = previews?.areGrabbed == true
        previews?.fill(around: { [weak self] in self?.position ?? 0 }) { [weak self] in
            guard let self else { return false }
            let isTired = !Platform.isMac && !isPaused && (ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
            let headStart = reserve != nil && reserve?.index?.isExact != true ? Self.littleAhead * 0.9 : (Platform.isMac ? 45.0 : 20.0)
            return Self.hasRoom(ahead: stored, left: duration - position, bytes: currentBuffer?.bytesAhead ?? 0, limit: playerLimit,
                                comesByItself: isHere || airPlay.isActive, areGrabbed: areGrabbed, isTired: isTired, headStart: headStart)
        }
    }

    /// Whether pictures along the timeline can come now without the film missing anything. It either has a head start, or doesn't come through this player's buffer: it's a download, or a TV plays it.
    nonisolated static func hasRoom(ahead: Double, left: Double, bytes: Int64, limit: Int64, comesByItself: Bool, areGrabbed: Bool, isTired: Bool, headStart: Double = Platform.isMac ? 45 : 20) -> Bool {
        // A phone that's hot or short of power has enough to do without taking pictures out of the file.
        if areGrabbed, isTired { return false }
        // The buffer of a heavy film is full before that many seconds are in it.
        return comesByItself || ahead >= min(headStart, left - 5) || bytes >= limit / 10 * 9
    }

    /// Where the original file can be read, whatever is being played.
    private func previewFile(_ client: JellyfinClient, item: Item, source: MediaSource) -> PreviewImages.File? {
        guard !item.isChannel, source.isInfiniteStream != true, duration > 0 else { return nil }
        if let file = Downloads.shared.file(for: item.id), Downloads.shared.entry(for: item.id)?.source?.id == source.id { return .init(url: file, headers: nil, duration: duration, mayFetch: true) }
        let url = client.url("/Videos/\(item.id)/stream\(source.fileExtension)", ["static": "true", "mediaSourceId": source.id, "tag": source.eTag, "deviceId": client.deviceID])
        // What's kept of the film serves both, so a place that's looked at is half way to being played.
        let shared = reserved == film(item, source) ? reserve?.source(for: .picture, name: "film" + source.fileExtension) : nil
        return .init(url: url, headers: "Authorization: MediaBrowser Token=\"\(client.token ?? "")\"", duration: duration, mayFetch: !isMetered, source: shared)
    }

    // MARK: Keeping parts of the film

    private static func headers(_ client: JellyfinClient) -> [String: String] {
        ["Authorization": "MediaBrowser Token=\"\(client.token ?? "")\"", "User-Agent": "Bloom/\(Device.version)"]
    }

    private var reach: Foresight.Reach { isMetered ? .sparing : .all }

    private func film(_ item: Item, _ source: MediaSource) -> Film? { source.size.map { Film(id: item.id, source: source.id, size: $0, tag: source.eTag) } }

    /// Keeps parts of a film that's read straight from its file on the server. Everything else is up to the player.
    private func newReserve(for item: Item, source: MediaSource, url: URL, method: PlayMethod, start: Double, reach: Foresight.Reach) -> Reserve? {
        let length = source.runTimeTicks.map { Double($0) / ticksPerSecond } ?? item.runtime
        guard method == .direct, item.isVideo, !item.isChannel, source.isInfiniteStream != true, source.liveStreamId == nil, source.isRemote != true, !url.isFileURL,
              [".mkv", ".webm", ".mp4", ".m4v", ".mov"].contains(source.fileExtension.lowercased()), let size = source.size, size > 0, length > 0, let client else { return nil }
        let indexKey = FilmIndexCache.key(server: client.base.absoluteString, source: source.id ?? item.id, size: size, tag: source.eTag)
        let cached = FilmIndexCache.shared.get(indexKey)
        let new = Reserve(url: url, headers: Self.headers(client), size: size, duration: length, start: start, reach: reach, index: cached) { parsed in
            FilmIndexCache.shared.set(parsed, for: indexKey)
        }
        new?.set(stepBack: Double(preferences.skipBack), stepForward: Double(preferences.skipForward))
        return new
    }

    /// Takes over what was opened ahead of time, goes on with the same film's, or starts anew.
    private func keepReserve(for item: Item, source: MediaSource, url: URL, method: PlayMethod, start: Double, from ready: Readiness?) {
        let film = film(item, source)
        if let taken = ready?.reserve, ready?.source == source.id, !taken.isBroken { ready?.reserve = nil; reserve = taken }
        else if film != nil, film == shunned { reserve = nil }
        else if let reserve, film != nil, reserved == film, method == .direct, !url.isFileURL, !reserve.isBroken { reserve.move(to: url, headers: client.map(Self.headers) ?? [:]) }
        else { reserve = newReserve(for: item, source: source, url: url, method: method, start: start, reach: reach) }
        reserved = reserve == nil ? nil : film
        reserve?.reach = reach
        noteText()
        reserve?.go(to: start, isEarly: resumed.early)
    }

    /// With subtitles from the file on, the player reads from a little earlier.
    private func noteText() {
        // By position, like the player's tracks.
        let own = (source?.subtitles ?? []).filter { $0.isExternal != true }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        reserve?.texts = Set(own.indices.filter { place in own[place].index.map { $0 == subtitleIndex || $0 == secondSubtitleIndex } == true })
    }

    /// The most that's fetched of a video before it plays.
    private static let headStart: Int64 = 24 << 20
    /// Twelve seconds of a video, because the player tries for eleven to get back to a server that went away. Most of what's opened ahead is never played.
    private static func firstBytes(of source: MediaSource) -> Int64 {
        guard let bitrate = source.bitrate, bitrate > 0 else { return headStart }
        let bytes = min(headStart, Int64(bitrate) / 8)
        return bytes > 0 ? min(headStart, bytes * 12) : headStart
    }

    /// How much the player itself holds on to. Little is enough with a reserve behind it.
    private func setCache(of player: MPVPlayer, isAhead: Bool, hasReserve: Bool) {
        let bytes = hasReserve ? Self.littleCache : Self.cacheBytes
        player.setProperty("cache", to: hasReserve ? "yes" : "auto")
        player.setProperty("cache-secs", to: hasReserve ? "\(Int(Self.littleAhead))" : "60")
        // Only the first seconds, until it really plays. With a reserve behind it, 8 MB is plenty before Play.
        player.setProperty("demuxer-max-bytes", to: "\(isAhead ? (hasReserve ? 8 << 20 : 24 << 20) : bytes)")
        player.setProperty("demuxer-max-back-bytes", to: "\(bytes / 4)")
    }

    func playbackInfo(_ client: JellyfinClient, item: Item, source: String?, start: Double, audio: Int?, subtitle: Int?,
                      profile: DeviceProfile? = nil) async throws -> PlaybackInfo {
        // The quality for home isn't the one for away.
        await newPlace?.value
        let automatic = item.isAudio ? preferences.musicBitrate : (isAtHome ? preferences.homeBitrate : preferences.awayBitrate)
        let limit = bitrateLimit ?? automatic
        var request = PlaybackInfoRequest(
            userId: client.userID, maxStreamingBitrate: limit > 0 ? limit : 1_000_000_000, startTimeTicks: Int64(start * ticksPerSecond),
            audioStreamIndex: audio, subtitleStreamIndex: subtitle, mediaSourceId: source,
            deviceProfile: profile ?? .mpv(bitrate: limit, maxHeight: preferences.maxHeight, channels: preferences.audioChannels, startsClockAgain: !client.isModern)
        )
        if preferences.audioChannels > 0 { request.maxAudioChannels = preferences.audioChannels }
        if preferences.burnInSubtitles { request.alwaysBurnInSubtitleWhenTranscoding = true }
        if fallback == .transcode {
            request.enableDirectPlay = false
            request.enableDirectStream = false
            request.allowVideoStreamCopy = false
        }
        return try await client.post("/Items/\(item.id)/PlaybackInfo", ["userId": client.userID], body: request, as: PlaybackInfo.self)
    }

    private func askHowToPlay(_ item: Item, source: String?, start: Double, audio: Int?, subtitle: Int?) async throws -> PlaybackInfo {
        // Asking opens a channel. One that was opened through two addresses is closed again for one of them.
        let closeOther: @MainActor (JellyfinClient, PlaybackInfo) -> Void = { client, info in
            if let source = info.mediaSources?.first { Task { await self.close(source, at: client) } }
        }
        return try await ask({ try await self.playbackInfo($0, item: item, source: source, start: start, audio: audio, subtitle: subtitle) }, unused: item.isChannel ? closeOther : nil)
    }

    private func streamURL(_ client: JellyfinClient, item: Item, source: MediaSource, session: String?) throws -> (URL, PlayMethod) {
        if source.supportsDirectPlay == true, fallback != .transcode {
            let url = client.url("/\(item.isAudio ? "Audio" : "Videos")/\(item.id)/stream\(source.fileExtension)", [
                "static": "true", "mediaSourceId": source.id, "tag": source.eTag, "playSessionId": session,
                "liveStreamId": source.liveStreamId, "deviceId": client.deviceID,
            ])
            return (url, .direct)
        }
        if let path = source.transcodingUrl, let url = client.resolve(path) {
            return (url, source.supportsDirectStream == true ? .stream : .transcode)
        }
        throw JellyfinError.server(0, "The server can't stream this file.")
    }

    private static func describe(_ code: String) -> String {
        switch code {
        case "NotAllowed": "You don't have permission to play this."
        case "NoCompatibleStream": "The server has no version of this that can be played."
        case "RateLimitExceeded": "The server is streaming to as many devices as it allows."
        default: "The server can't play this."
        }
    }

    // MARK: The player

    /// Reuses the player when its settings still fit, so picture in picture carries on into the next episode.
    private func preparedPlayer(for source: MediaSource, client: JellyfinClient) -> MPVPlayer {
        let configuration = configuration(for: source, client: client)
        if let player, player.configuration == configuration {
            prepareSmallWindow()
            if configuration.videoOutput == .sampleBuffer { player.prepareWithoutView() }
            return player
        }
        let player = takeSpare(for: configuration) ?? newPlayer(configuration)
        if configuration.videoOutput == .sampleBuffer { player.prepareWithoutView() }
        adopt(player, source: source)
        return player
    }

    /// Keeps one idle player initialized so cold plays skip libmpv creation and handle init.
    func warmSpare(after delay: Double = 0) {
        spareTask?.cancel()
        guard let client else { return }
        let config = defaultConfiguration(client: client)
        if let spare = sparePlayer, spare.configuration == config { return }
        spareTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, let client = self.client else { return }
            let config = self.defaultConfiguration(client: client)
            if let existing = self.sparePlayer, existing.configuration == config { return }
            self.sparePlayer?.stop()
            let warm = self.newPlayer(config)
            warm.prepareWithoutView()
            self.sparePlayer = warm
        }
    }

    private func takeSpare(for configuration: MPVPlayerConfiguration) -> MPVPlayer? {
        guard let spare = sparePlayer, spare.configuration == configuration else { return nil }
        sparePlayer = nil
        return spare
    }

    func dropSpare() {
        spareTask?.cancel()
        spareTask = nil
        sparePlayer?.stop()
        sparePlayer = nil
    }

    private func newPlayer(_ configuration: MPVPlayerConfiguration) -> MPVPlayer {
        let player = MPVPlayer(configuration: configuration)
        player.setTextSubtitleInterceptionEnabled(true)
        #if DEBUG
        player.logHandler = { NSLog("mpv: %@", String(describing: $0)) }
        #endif
        return player
    }

    /// Makes a player the one that's on the screen and in charge.
    private func adopt(_ player: MPVPlayer, source: MediaSource) {
        self.player?.stop()
        eventTask?.cancel()
        captionTask?.cancel()
        self.player = player
        prepareSmallWindow(of: player)
        player.pictureInPicture.userInterfaceRestorationHandler = { [weak self] in
            // Stopping playback also closes the small window; there's nothing to come back to then.
            guard let self, isVideo else { return false }
            showsPlayer = true
            Platform.activate()
            // The picture flies back to the player's own view, which needs a moment to appear.
            try? await Task.sleep(for: .milliseconds(350))
            return true
        }
        eventTask = Task { [weak self] in
            for await event in player.makeEventStream() { self?.handle(event) }
        }
        captionTask = Task { [weak self] in
            for await snapshot in player.makeTextSubtitleStream() { self?.captions = snapshot }
        }
    }

    // MARK: Getting ready ahead of time

    /// Everything that goes before the first picture of something that will probably be played next.
    @MainActor private final class Readiness {
        struct Answer: Sendable { var info: PlaybackInfo; var start: Double }
        let item: Item
        let settings: Settings
        let made = Date()
        var queue: Task<([Item], Int), any Error>?
        var resolvedQueue: ([Item], Int)?
        var intros: Task<[Item]?, Never>?
        var resolvedIntros: [Item]?
        /// The item with its chapters and streams, which some servers take a second over.
        var full: Task<Item?, Never>?
        var resolvedFull: Item?
        var answer: Task<Answer?, Never>?
        var resolvedAnswer: Answer?
        var warming: Task<Void, Never>?
        var opening: Task<Void, Never>?
        var player: MPVPlayer?
        var reserve: Reserve?
        /// The version that's open, and where.
        var source: String?, start = 0.0
        /// The network may have changed by the time someone presses play.
        var startsAtKeyFrame = false
        /// The subtitles that the player was told to show.
        var subtitle: Int?
        init(_ item: Item, _ settings: Settings) { self.item = item; self.settings = settings }

        func takePlayer(_ configuration: MPVPlayerConfiguration, source: String?, at start: Double, allowingEarly: Bool) -> MPVPlayer? {
            guard !startsAtKeyFrame || allowingEarly else { return nil }
            guard let player, player.configuration == configuration, self.source == source, abs(self.start - start) < 0.5, player.state.error == nil else { return nil }
            self.player = nil
            return player
        }

        /// Reuses an already-open player for the same direct source at a different start position (such as "Play from the start"), seeking in place instead of reloading.
        func takeSeekablePlayer(_ configuration: MPVPlayerConfiguration, source: String?) -> MPVPlayer? {
            guard let player, player.configuration == configuration, self.source == source, player.state.error == nil,
                  player.state == .paused || player.state == .ready || player.state == .playing else { return nil }
            self.player = nil
            return player
        }

        /// Reuses the initialized player even when seeking to a different start position (e.g. "Play from the start").
        func takeReusablePlayer(_ configuration: MPVPlayerConfiguration) -> MPVPlayer? {
            guard let player, player.configuration == configuration, player.state.error == nil else { return nil }
            self.player = nil
            return player
        }

        /// Closes the decoded player while keeping any lightweight reserve bytes warm on disk.
        func closePlayer() {
            opening?.cancel()
            opening = nil
            player?.stop()
            player = nil
            reserve?.reach = .peek
        }

        /// Lets go of the video. What was looked up stays.
        func close() {
            warming?.cancel()
            warming = nil
            opening?.cancel()
            opening = nil
            player?.stop()
            player = nil
            reserve?.discard()
            reserve = nil
        }

        func drop() {
            close()
            queue?.cancel()
            intros?.cancel()
            full?.cancel()
            answer?.cancel()
        }
    }

    /// What's been looked up, the newest last. At most one of them has its video open, because that takes memory.
    @ObservationIgnored private var ahead: [Readiness] = []
    /// A connection that nothing is read from is closed by the server sooner or later.
    static var readyFor = 150.0
    /// What was looked up holds for longer, and a list says when someone's place has changed.
    static var knownFor = 900.0
    private static let mostKnown = 10
    private static let mostWarmReserves = 4
    /// How the player reaches the speaker on iPhone and iPad.
    private static let speaker = "avfoundation,"

    private func isUsable(_ ready: Readiness, for item: Item) -> Bool {
        guard ready.item.id == item.id, Self.lasting(ready.settings) == Self.lasting(preferences.settings), !isOld(ready) else { return false }
        if item.userData == nil { return true }
        if ready.item.userData != nil { return abs(ready.item.resumePosition - item.resumePosition) < 1 }
        if let full = ready.resolvedFull { return abs(full.resumePosition - item.resumePosition) < 1 }
        if ready.resolvedAnswer != nil { return abs(ready.item.resumePosition - item.resumePosition) < 1 }
        return true
    }

    /// The next song waits for as long as this one takes, which can be an hour.
    private func isOld(_ ready: Readiness) -> Bool { ready.item.isVideo && Date().timeIntervalSince(ready.made) >= Self.knownFor }

    /// The settings without those that change while something waits, and that it's given once it plays.
    private static func lasting(_ settings: Settings) -> Settings {
        var settings = settings
        (settings.volume, settings.muted, settings.speed, settings.lastLibrary, settings.lastTab) = (0, false, 1, [:], [:])
        return settings
    }

    private func readiness(for item: Item) -> Readiness? { ahead.last { isUsable($0, for: item) } }

    /// Whether a title's video is open, and whether anything is known about it.
    func isReady(for item: Item) -> (known: Bool, open: Bool) { readiness(for: item).map { (true, $0.player != nil) } ?? (false, false) }

    /// Looks up everything needed to play something, and opens it paused on its first picture, so that playing it only means letting go.
    /// Nothing is reported to the server.
    /// - Parameters:
    ///   - opens: whether to open the decoded player paused at the first picture.
    ///   - afterThis: whether it may be prewarmed while something else is currently playing (e.g. next episode, hovered tray card, or song row).
    ///   - warmBytes: when `opens` is false, warm a lightweight Reserve (index + first ~2s capped at ~4 MB on disk, zero decoders) on unmetered networks.
    func getReady(for item: Item, opens: Bool, afterThis: Bool = false, warmBytes: Bool = false) {
        guard let client, afterThis || !isActive && !isPreparing, !sync.isActive, !airPlay.isActive, item.isVideo || item.isAudio, !item.isMissing else { return }
        let localFile = Downloads.shared.file(for: item.id)
        let download = localFile == nil ? nil : Downloads.shared.entry(for: item.id)
        if localFile != nil, !opens { return }
        let ready: Readiness
        if let known = readiness(for: item) { ready = known } else {
            forget { $0.item.id == item.id || isOld($0) }
            if ahead.count >= Self.mostKnown, let oldest = ahead.first(where: { $0.opening == nil }) { forget { $0 === oldest } }
            ready = Readiness(item, preferences.settings)
            ahead.append(ready)
            if localFile != nil, let download, let localSource = download.kept ?? download.source {
                let saved = download.place.map { $0.isFinished ? 0 : $0.seconds } ?? max(item.resumePosition, download.item.resumePosition)
                let start = max(0, saved - Double(preferences.resumeRewind))
                let info = PlaybackInfo(mediaSources: [localSource])
                let answer = Readiness.Answer(info: info, start: start)
                ready.resolvedAnswer = answer
                ready.resolvedFull = download.item
                ready.answer = Task { answer }
                ready.full = Task { download.item }
                let companions = Downloads.shared.companions(of: item)
                if !companions.isEmpty {
                    let result = (companions, companions.firstIndex { $0.id == item.id } ?? 0)
                    ready.resolvedQueue = result
                    ready.queue = Task { result }
                }
            } else {
                ready.queue = Task {
                    let result = try await QueueBuilder(client: client).build(for: item)
                    ready.resolvedQueue = result
                    return result
                }
                if preferences.cinemaMode, item.type == "Movie", item.resumePosition == 0 {
                    ready.intros = Task {
                        let list = try? await client.intros(item.id)
                        ready.resolvedIntros = list ?? []
                        return list
                    }
                }
                let full = Task { () -> Item? in
                    let detail = try? await client.item(item.id)
                    if let detail { ready.resolvedFull = detail }
                    return detail
                }
                ready.full = full
                ready.answer = Task {
                    // A song that follows another starts at the beginning.
                    var start = item.isAudio ? 0 : item.resumePosition
                    let needsResumeFromFull = item.isVideo && item.userData == nil
                    if !needsResumeFromFull { start = max(0, start - Double(preferences.resumeRewind)) }
                    // Ask PlaybackInfo in parallel with item details even when the card lacked UserData; DirectPlay ignores startTimeTicks.
                    async let askedInfo = try? playbackInfo(client, item: item, source: nil, start: start, audio: nil, subtitle: nil)
                    if needsResumeFromFull {
                        start = max(0, (await full.value?.resumePosition ?? 0) - Double(preferences.resumeRewind))
                    }
                    var info = await askedInfo
                    if needsResumeFromFull, start > 0, info?.mediaSources?.first?.supportsDirectPlay != true {
                        info = try? await playbackInfo(client, item: item, source: nil, start: start, audio: nil, subtitle: nil)
                    }
                    guard let info, info.errorCode == nil, info.mediaSources?.isEmpty == false else { return nil }
                    let answer = Readiness.Answer(info: info, start: start)
                    ready.resolvedAnswer = answer
                    return answer
                }
                // An answer that never came is asked for again the next time.
                Task { if await ready.answer?.value == nil { forget { $0 === ready } } }
            }
        }
        // Lightweight byte-only prewarming (index + first ~2s on disk, no decoder) for secondary cards.
        if !opens, warmBytes, localFile == nil, item.isVideo, !isMetered, !ProcessInfo.processInfo.isLowPowerModeEnabled,
           ready.reserve == nil, ready.warming == nil, ready.opening == nil {
            ready.warming = Task {
                guard let answer = await ready.answer?.value, !Task.isCancelled, let source = answer.info.mediaSources?.first,
                      case let (url, method)? = try? streamURL(client, item: item, source: source, session: answer.info.playSessionId), method == .direct else { return }
                guard ahead.contains(where: { $0 === ready }), ready.reserve == nil, ready.opening == nil, afterThis || !isActive else { return }
                let activePeeks = ahead.filter { $0 !== ready && $0.player == nil && $0.reserve != nil }
                if activePeeks.count >= Self.mostWarmReserves, let oldest = activePeeks.first {
                    oldest.reserve?.discard()
                    oldest.reserve = nil
                    oldest.warming?.cancel()
                    oldest.warming = nil
                }
                if let reserve = newReserve(for: item, source: source, url: url, method: method, start: answer.start, reach: .peek) {
                    ready.reserve = reserve
                    ready.source = source.id
                    ready.start = answer.start
                    if answer.start > 0 && startsEarly { reserve.go(to: answer.start, isEarly: true) }
                }
            }
            return
        }
        guard opens, ready.opening == nil else { return }
        for other in ahead where other !== ready { other.closePlayer() }
        // Counted from here, however long the server takes, because the page asks again a second after it's let go.
        let asked = Date()
        @MainActor func wait(until age: Double) async { try? await Task.sleep(for: .seconds(age - Date().timeIntervalSince(asked))) }
        ready.opening = Task {
            // A trailer goes before the film, so the film itself can wait.
            if let intros = await ready.intros?.value, !intros.isEmpty { return }
            guard let answer = await ready.answer?.value, !Task.isCancelled, let source = answer.info.mediaSources?.first else { return }
            let url: URL
            let method: PlayMethod
            if let localFile {
                (url, method) = (localFile, .direct)
            } else if case let (stream, playMethod)? = try? streamURL(client, item: item, source: source, session: answer.info.playSessionId), playMethod == .direct {
                (url, method) = (stream, playMethod)
            } else {
                return
            }
            let configuration = configuration(for: source, client: client)
            @MainActor func isWanted() -> Bool { if Task.isCancelled || !ahead.contains(where: { $0 === ready }) { false } else { afterThis || !isActive } }
            guard isWanted() else { return }
            #if os(iOS)
            await AudioSession.prepare()
            guard isWanted() else { return }
            #endif
            let player = takeSpare(for: configuration) ?? newPlayer(configuration)
            if item.isAudio { return open(url, for: ready, source: source, in: player) }
            #if os(iOS)
            // Reaching for the speaker would stop the music that another app is playing, so that waits until this really plays.
            player.setProperty("ao", to: "null")
            #endif
            if let existing = ready.reserve, ready.source == source.id, !existing.isBroken {
                existing.reach = .start
            } else if !url.isFileURL {
                ready.reserve = newReserve(for: item, source: source, url: url, method: method, start: answer.start, reach: .start)
            }
            ready.startsAtKeyFrame = answer.start > 0 && startsEarly && !url.isFileURL
            if ready.startsAtKeyFrame { ready.reserve?.go(to: answer.start, isEarly: true) }
            setCache(of: player, isAhead: true, hasReserve: ready.reserve != nil)
            let few = ready.reserve == nil && !url.isFileURL ? Self.firstBytes(of: source) : nil
            if let few { player.setProperty("demuxer-max-bytes", to: "\(few)") }
            player.setVolume(preferences.volume)
            player.setMuted(preferences.muted)
            player.setProperty("hr-seek", to: ready.startsAtKeyFrame ? "no" : "default")
            if configuration.videoOutput == .sampleBuffer { player.prepareWithoutView() }
            player.load(ready.reserve?.source(for: .film, name: "film" + source.fileExtension) ?? .init(url: url), playAutomatically: false, startTime: .seconds(answer.start))
            ready.player = player
            Stopwatch.note("ahead: opening")
            let tracks = Self.tracks(in: source, audio: nil, subtitle: nil, like: afterThis ? userTracks : nil)
            name(tracks, of: source, to: player)
            ready.source = source.id
            ready.start = answer.start
            ready.subtitle = tracks.subtitle
            if let few {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                // A line that hasn't brought half of them by now is hardly faster than the film, which would soon stop without a head start.
                let isSlow = player.currentBufferStatus.bytesAhead < few * 45 / 100
                if isSlow { player.setProperty("demuxer-max-bytes", to: "\(Self.headStart)") }
                await wait(until: Self.readyFor * 0.9)
                var held = player.currentBufferStatus.bytesAhead
                await wait(until: Self.readyFor)
                // A head start takes minutes to fetch, so it's kept even when the connection may be gone. There's plenty to play until there's a new one.
                // One that failed or broke off on the way is let go, and the page opens another.
                while isSlow, !Task.isCancelled, player.state.error == nil, Date().timeIntervalSince(ready.made) < Self.knownFor {
                    let now = player.currentBufferStatus
                    guard now.bytesAhead > held || now.bytesAhead > Self.headStart * 9 / 10 || now.bufferedDurationAhead > .seconds(55) else { break }
                    held = now.bytesAhead
                    try? await Task.sleep(for: .seconds(Self.readyFor * 0.1))
                }
            } else {
                try? await Task.sleep(for: .seconds(Self.readyFor))
            }
            if !Task.isCancelled { ready.close() }
        }
    }

    /// Lets go of whatever video is open, and keeps what was looked up.
    func closeReadiness() { for ready in ahead where ready.item.isVideo { ready.close() } }

    /// - Parameter all: the next song too, which is wanted for as long as music plays, wherever the app is.
    func dropReadiness(all: Bool = false) { forget { all || $0.item.isVideo } }

    /// Opens a song, which needs no picture. Fifteen seconds are enough to go on from however long it waits, and all that's lost if something else is played.
    private func open(_ url: URL, for ready: Readiness, source: MediaSource, in player: MPVPlayer) {
        #if os(iOS)
        player.setProperty("ao", to: "null")
        #endif
        player.setProperty("demuxer-max-bytes", to: "\(max(1 << 18, Int64(source.bitrate ?? 1_000_000) / 8 * 15))")
        player.load(url, playAutomatically: false, startTime: .zero)
        ready.player = player
        ready.source = source.id
    }

    /// The entry after a song that's been looked up, and how much of the song itself was in by then: 1 for most of a minute ahead, 2 for all of it.
    @ObservationIgnored private var following: (entry: UUID?, stage: Int)?

    /// Has the next song ready while this one plays, so that there's no silence between them and Next answers at once.
    /// It's only opened when this one has enough in hand, as on a line that's hardly faster than the music this one would stop for it.
    private func followSong(at time: Double) {
        guard isAudio, hasStarted, !isPreparing else { return }
        // This one plays again, is the last, or is played by something else. What helped a song that wouldn't play is no guide to the next.
        let isAlone = repeatMode == .one || sleepTimer == .endOfItem || sync.isActive || airPlay.isActive || fallback != .none || bitrateLimit != nil
        let next = isAlone ? nil : nextEntry ?? (repeatMode == .all && index > 0 ? queue.first : nil)
        let song = next.flatMap { $0.item.isAudio && !$0.item.isChannel ? $0 : nil }
        let length = player?.duration.seconds ?? 0, isHere = entry.map { Downloads.shared.file(for: $0.item.id) != nil } ?? false
        let stage = isHere || length > 0 && bufferedEnd > length - 1 ? 2 : bufferedEnd - time > 50 ? 1 : 0
        if let following, following.entry == song?.id, following.stage >= stage { return }
        following = (song?.id, stage)
        forget { $0.item.isAudio && $0.item.id != song?.item.id }
        if let song { getReady(for: song.item, opens: stage > 0, afterThis: true) }
    }

    private func forget(_ isOld: (Readiness) -> Bool) {
        for ready in ahead where isOld(ready) { ready.drop() }
        ahead.removeAll(where: isOld)
    }

    private func defaultConfiguration(client: JellyfinClient) -> MPVPlayerConfiguration {
        let output: MPVPlayerConfiguration.VideoOutput = preferences.renderer == .metal ? .metal : .sampleBuffer
        return makeConfiguration(output: output, width: 0, client: client)
    }

    func configuration(for source: MediaSource, client: JellyfinClient) -> MPVPlayerConfiguration {
        let output: MPVPlayerConfiguration.VideoOutput = switch preferences.renderer {
        case .metal: .metal
        case .native: .sampleBuffer
        case .automatic: fallback == .none && !(source.video?.rangeLabel == "Dolby Vision" && Self.lacksNativeDolbyVision) ? .sampleBuffer : .metal
        }
        return makeConfiguration(output: output, width: source.video?.width ?? 0, isFormerlyDolby: source.video?.isFormerlyDolby == true, client: client)
    }

    private func makeConfiguration(output: MPVPlayerConfiguration.VideoOutput, width: Int, isFormerlyDolby: Bool = false, client: JellyfinClient) -> MPVPlayerConfiguration {
        var options = [
            // The header keeps the token out of URLs and logs.
            "http-header-fields": "Authorization: MediaBrowser Token=\"\(client.token ?? "")\"",
            "user-agent": "Bloom/\(Device.version)",
            "sub-auto": "no", "audio-file-auto": "no", "cover-art-auto": "no",
            "sub-visibility": "yes",
            "replaygain": preferences.normalization == .off ? "no" : preferences.normalization.rawValue,
            // Decodes on a thread of its own, a few frames ahead, so that a slow frame or a busy moment isn't a missing one.
            "vd-queue-enable": "yes", "vd-queue-max-samples": "6", "vd-queue-max-secs": "1", "vd-queue-max-bytes": "\(256 << 20)",
        ]
        // mpv's own menus and overlays are Lua, whose compiler a hardened app may not run. They'd be hidden here anyway.
        // The iPhone and iPad build has no Lua, and refuses options it doesn't know.
        #if os(macOS)
        options["ytdl"] = "no"
        for script in ["scripts", "console", "stats-overlay", "select", "positioning", "commands", "auto-profiles", "context-menu"] { options["load-" + script] = "no" }
        #endif
        // The system's own decoder believes a film that says it has Dolby Vision, and stops when there is none. It doesn't look when mpv copies the pictures.
        if isFormerlyDolby, output == .sampleBuffer, preferences.hardwareDecoding { options["hwdec"] = "videotoolbox-copy" }
        if preferences.audioChannels == 2 { options["audio-channels"] = "stereo" }
        if preferences.audioChannels == 6 { options["audio-channels"] = "5.1,stereo" }
        if preferences.passthrough { options["audio-spdif"] = "ac3,eac3,dts-hd,truehd" }
        if preferences.subtitleOverrideStyled { options["sub-ass-override"] = "force" }
        if !preferences.subtitleFont.isEmpty { options["sub-font"] = preferences.subtitleFont }
        if output == .metal {
            options["gpu-shader-cache"] = "yes"
            if let dir = Self.shaderCacheDirectory { options["gpu-shader-cache-dir"] = dir }
        }
        return MPVPlayerConfiguration(
            additionalOptions: options, automaticallyPlays: true,
            cache: .init(mode: .automatic, maximumBytes: Self.cacheBytes, maximumBackBytes: Self.cacheBytes / 4),
            dolbyVisionPolicy: .profile7Compatibility,
            hardwareDecoding: preferences.hardwareDecoding ? .automatic : .disabled,
            hdrPolicy: preferences.hdr == .off ? .disabled : .automatic,
            initialBufferDuration: .zero,
            logLevel: ProcessInfo.processInfo.environment["BLOOM_MPV_LOG"] == nil ? .warning : .verbose,
            networkCacheDuration: .seconds(60),
            // Only matters where mpv draws the picture itself. The best scaling is more than a phone can do 24 times a second in 4K.
            renderingQuality: .init(preset: Platform.isMac ? .highQuality : output == .sampleBuffer ? .balanced : width > 2000 ? .battery : .balanced),
            // In picture in picture they're part of the film's picture, whose 100 nits are as bright as white elsewhere on the screen.
            subtitleLuminance: 100,
            videoOutput: output
        )
    }

    private static let shaderCacheDirectory: String? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Shaders", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.path
    }()

    /// How much of a video is kept in memory. The system closes an app that takes too much of a phone's.
    private static let cacheBytes = Int64(min(400 << 20, ProcessInfo.processInfo.physicalMemory / 24))
    /// The same with a reserve behind it, in bytes and in seconds.
    private static let littleCache = min(cacheBytes, 96 << 20), littleAhead = 12.0

    private func handle(_ event: MPVPlaybackEvent) {
        guard let player, event.generation == player.generation else { return }
        switch event.change {
        case let .stateChanged(state):
            defer { sync.check() }
            if state == .seeking { aim?.hasLeft = true } else { settle() }
            // While something is looked up, this is still about what was on before, and says nothing about what comes.
            guard lookedUp == nil else { return nowPlaying.stateChanged() }
            switch state {
            case .playing, .paused, .ready:
                Stopwatch.note("\(state)")
                if isPreparing { isPreparing = false }
                applyTracksIfReady()
                noteStarted()
                if !reportedStart { reportStart() }
                nowPlaying.stateChanged()
            case .ended:
                if !isPreparing, error == nil { finished() }
            case let .failed(failure):
                recover(from: failure.localizedDescription)
            default: break
            }
        case .mediaInformationChanged, .snapshot, .readinessChanged:
            settle()
            applyTracksIfReady()
            if lookedUp == nil { noteStarted() }
        case .pauseChanged:
            if reportedStart { report() }
            keepAwake()
            nowPlaying.stateChanged()
            if player.isPaused { fillPreviews() }
        case .seekCompleted:
            settle()
            if lookedUp == nil { noteStarted() }
            sync.check()
            report()
            nowPlaying.stateChanged()
        case let .error(failure, fatal):
            if fatal, lookedUp == nil { recover(from: failure.localizedDescription) } else { NSLog("Bloom: playback warning: %@", failure.localizedDescription) }
        default: break
        }
    }

    /// Some versions of the system don't hand over Dolby Vision's own metadata. mpv then does the mapping itself, still in HDR.
    /// Remembered so that later films don't start with an attempt that can't work, and forgotten when the system is updated.
    private static var lacksNativeDolbyVision: Bool {
        get { UserDefaults.standard.string(forKey: "noNativeDolbyVision") == ProcessInfo.processInfo.operatingSystemVersionString }
        set { UserDefaults.standard.set(newValue ? ProcessInfo.processInfo.operatingSystemVersionString : nil, forKey: "noNativeDolbyVision") }
    }

    /// Tries the GPU renderer and then the server's transcoder before giving up.
    private func recover(from reason: String) {
        guard !isRecovering else { return }
        isRecovering = true
        NSLog("Bloom: playback failed (%@, stage %d)", reason, fallback.rawValue)
        guard entry != nil, !isAudio || fallback != .transcode else { return fail(reason) }
        let position = max(lastPosition, self.position), paused = isPaused
        // It's still what was picked then, unless some of it has played.
        let picked = reportedStart ? Moment() : pickedAt
        if reserve?.isBroken == true {
            // That may be all that's wrong. The player reads the file by itself then, once more in the same way, and in the same window.
            shunned = reserved
            Task { await load(index, position: position, source: source?.id, audio: audioIndex, subtitle: subtitleIndex, paused: paused, since: picked, keepsFallback: true) }
            return
        } else {
            switch fallback {
            case .none:
                if reason.contains("Dolby Vision") { Self.lacksNativeDolbyVision = true }
                fallback = isAudio || preferences.renderer == .metal ? .transcode : .metal
            case .metal: fallback = .transcode
            case .transcode: return fail("This video can't be played. \(reason)")
            }
        }
        guard isInPictureInPicture || isEnteringPictureInPicture else {
            Task { await load(index, position: position, source: source?.id, audio: audioIndex, subtitle: subtitleIndex, paused: paused, since: picked, keepsFallback: true) }
            return
        }
        // The small window belongs to the output that just failed, and has to close before the next one takes over or it stays
        // on the screen, empty. The system closes it only while the app is in front, so until then it holds the last picture.
        let generation = loadGeneration
        Task {
            await Platform.isInFront()
            let wasOpen = isInPictureInPicture
            player?.pictureInPicture.stop()
            for _ in 0..<30 where isInPictureInPicture || isEnteringPictureInPicture { try? await Task.sleep(for: .milliseconds(100)) }
            guard generation == loadGeneration else { return }
            await load(index, position: position, source: source?.id, audio: audioIndex, subtitle: subtitleIndex, paused: paused || !wasOpen, keepsFallback: true)
        }
    }

    /// The film goes on at a receiver, and whatever went wrong here is over with that. Says where.
    func handOver() -> Double {
        let place = resumePlace
        // A failure that nobody was told of yet still has to show, or start again once the server is found.
        if error != nil { error = nil }
        isRecovering = false
        return place
    }

    /// - Parameter again: asks for it once more, just as it was picked.
    /// - Parameter isAside: something else is on, and nothing has been done to it yet.
    /// - Parameter unlessItPlays: what's open may begin after all, and then nothing failed.
    private func fail(_ error: any Error, at place: Double?, again: @escaping () -> Void, isAside: Bool = false, unlessItPlays: Bool = false) {
        let retry = Retry(place: place, ask: again)
        guard (error as? JellyfinError)?.isSilence == true else {
            fail(error.localizedDescription, isAside: isAside)
            if !isAside { retrySelection = retry }
            return
        }
        startOver = again
        if !isAside { retrySelection = retry }
        let generation = loadGeneration, end = Date() + 5
        Task {
            // Nobody needs to see this when the server is found in a moment.
            while addressChecks > 0, startOver != nil, generation == loadGeneration, Date() < end, !(unlessItPlays && tracksApplied) { try? await Task.sleep(for: .milliseconds(100)) }
            guard startOver != nil, generation == loadGeneration else { return }
            if unlessItPlays, tracksApplied, let entry { return carryOn(with: entry.item) }
            // A receiver may have been chosen since.
            if !isAside { airPlay.halt() }
            fail(error.localizedDescription, isAside: isAside)
            if !isAside { (retrySelection, startOver) = (retry, again) }
        }
    }

    private func restoreCurrentItem() {
        startOver = nil
        if let failedBefore, airPlay.isActive ? airPlay.isHalted : player?.state.isTerminal == true {
            // It's still that way with what's on, and Play asks for that again at its place.
            error = failedBefore.text
            retrySelection = failedBefore.again
        } else if !airPlay.isActive {
            // Nobody has listened to the player since this was picked.
            switch player?.state {
            case .ended? where reportedStart && !isMeantToPause: finished()
            case let .failed(failure)?: recover(from: failure.localizedDescription)
            case .playing?: reportStart()
            default: break
            }
        }
        updateAwake()
        nowPlaying.stateChanged()
    }

    private func fail(_ text: String, isAside: Bool = false) {
        let wasMovingOn = isMovingOn
        lookedUp = nil
        if isAside {
            message = text
            return restoreCurrentItem()
        }
        isElsewhere = !isRecovering && !showsStaleFrame
        isPreparing = false
        error = text
        isUnopened = wasMovingOn
        if case .failed? = player?.state { player?.pictureInPicture.stop() }
        // Neither may the last one play on, nor this one begin after all.
        let neverOpened = openedID != item?.id
        if neverOpened || !reportedStart && !airPlay.isActive {
            player?.stop()
            if neverOpened { openedID = nil }
            reserve?.discard()
            reserve = nil
            reserved = nil
        }
        if !showsPlayer { message = text }
        updateAwake()
        checkConnection()
        nowPlaying.stateChanged()
    }

    // MARK: Controls

    func togglePlay() { offersPlay || asksStillWatching ? resume() : pause() }

    func pause() {
        if sync.isShared { return sync.requestPause() }
        applyPause()
    }

    func resume() {
        if asksStillWatching { return keepWatching() }
        autoplayed = 0
        if sync.isShared, error == nil { return sync.requestPlay() }
        applyPlay()
    }

    func applyPause() {
        isMeantToPause = true
        if airPlay.isActive { airPlay.pause() } else { player?.pause() }
    }
    /// The controls can reflect the group's intent while the old player stays paused.
    func groupWillPlay() {
        if isPreparing && isMovingOn { isMeantToPause = false }
    }

    func applyPlay() {
        // A change of quality can fail while the film plays on in the small window.
        if error != nil, airPlay.isActive || showsPlayer || player?.state.isTerminal != false { return tryAgain() }
        isMeantToPause = false
        if airPlay.isActive { return airPlay.play() }
        // What was on before stays as it is while something else is on its way. Only music is looked up while that goes on.
        guard let player, lookedUp == nil || !(isMovingOn && isPreparing) && player.state != .ended && player.state != .stopped else { return }
        // What's on its way opens playing anyway, at its place.
        if isPreparing, player.state.isTerminal { return }
        if player.state == .ended || player.state == .stopped { Task { await load(index, position: 0) } } else { player.play() }
    }

    /// - Parameter slack: How many seconds beside the place are close enough, for one that was only pointed at.
    func seek(to time: Double, exact: Bool = true, slack: Double = 0) {
        // While something else is looked up, the player still holds what was on before, and that stays where it was.
        guard !showsStaleFrame, !isLive || player?.isSeekable == true else { return }
        let target = reachable(time)
        // Everybody in the group goes along, but only to where the hand lets go.
        if sync.isShared { if exact, error == nil { sync.requestSeek(target) }; return }
        applySeek(target, exact: exact, slack: .init(before: slack, after: slack))
    }

    private func reachable(_ time: Double) -> Double { min(max(0, time), max(0, duration > 0 ? duration - 0.5 : .greatestFiniteMagnitude)) }

    /// - Parameter step: How far that is, when it's by one of the steps that the buttons and keys take.
    func applySeek(_ target: Double, exact: Bool = true, slack: Foresight.Slack = .init(), step: Double? = nil) {
        let now = Reserve.now
        var place = target, beyond: Double?
        if !airPlay.isActive, let film = reserve?.index, target < film.duration - 5 {
            if exact, let near = Foresight.landing(at: target, slack, in: film) { place = near; beyond = film.beyond }
            if !exact, let last = film.keyFrame(before: target) { place = last; beyond = film.beyond }
        }
        lastPosition = place
        seeks += 1
        owed = step == nil ? 0 : target - place
        lastSkip = step == nil ? 0 : now
        // Going back to before a segment should offer or skip it again.
        for segment in segments where segment.start > place { skipped.remove(segment.id ?? "") }
        if airPlay.isActive { receiver.stopped(); return airPlay.seek(to: target) }
        reserve?.go(to: place, step: step, owed: owed, passing: !exact)
        if sync.isActive, step != nil { reserve?.look(at: nil) }
        // Music that the server converts can't go everywhere, so that only shows where it really is.
        if isVideo, player != nil { aim = Aim(time: place, since: now) }
        // The player may still be told to start at a key frame.
        if !hasStarted { player?.setProperty("hr-seek", to: "default") }
        resumed.early = false
        // A little past the key frame, so that rounding never makes it the one before. Before the first picture only an exact place is gone to at once.
        player?.seek(to: .seconds(place + (beyond ?? 0)), precision: exact && (beyond == nil || !hasPicture) ? .exact : .keyframes)
        beat()
        wentAt = Reserve.now
        makeWay()
    }

    /// Goes on by one step. Several of them quickly after another add up, wherever the picture has got to.
    func skip(_ seconds: Double) {
        guard !showsStaleFrame, !isLive || player?.isSeekable == true else { return }
        if sync.isShared {
            guard error == nil else { return }
            // The clock stays where the group is until the server answers, but the next press starts at the last target.
            let from = sync.pendingSeek ?? aim?.time ?? position
            return sync.requestSeek(reachable(from + seconds), step: seconds)
        }
        let target = reachable(position + (Reserve.now - lastSkip < Foresight.makesUp ? owed : 0) + seconds)
        applySeek(target, slack: Foresight.slack(for: seconds), step: seconds)
    }

    /// Lets go of the aim once the picture is there.
    private func settle() {
        guard let aim else { return }
        guard let player, !airPlay.isActive else { return self.aim = nil }
        let age = Reserve.now - aim.since
        switch player.state {
        case .playing, .paused, .ready:
            let past = player.currentPosition.seconds - aim.time
            guard past > -1 && past < 1.5 + age * speed || aim.hasLeft && age > 0.5 || age > 5 else { return }
            Stopwatch.note("landed at \(Int(aim.time)) after \(Int(age * 1000)) ms")
        case .loading, .seeking, .buffering: return
        default: break
        }
        self.aim = nil
    }

    /// A finger moves along the timeline, or a pointer over it. Nothing when it's gone.
    /// - Parameter grain: How many seconds of film one point of the line stands for.
    func look(at time: Double?, grain: Double = 1) {
        lookTask?.cancel()
        guard let time, isVideo, !showsStaleFrame, !isLive, !airPlay.isActive, duration > 0 else {
            glide.reset()
            previews?.expect(nil)
            prepareGroupSeek()
            return
        }
        glide.grain = grain
        glide.move(to: time, at: Reserve.now)
        // Something asked for should have the time to get here before it's given up for a place further on.
        if Reserve.now - lastLook > min(0.4, max(0.05, 2 * (reserve?.line.delay ?? 0))) { expect() }
        // Nothing says that it has stopped.
        lookTask = Task {
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { expect() }
        }
    }

    /// Keep the requested place on its way while the group answers. Only the server moves the player.
    func prepareGroupSeek() {
        lookTask?.cancel()
        guard let reserve, !airPlay.isActive, let place = sync.pendingSeek else { reserve?.look(at: nil); return }
        reserve.look(at: [.init(time: place, around: 0)])
        lookTask = Task { [weak reserve] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { reserve?.look(at: nil) }
        }
    }

    /// Gets the place ready where the hand will probably stop.
    private func expect() {
        lastLook = Reserve.now
        makeWay()
        var aims = glide.aims(at: lastLook, duration: duration)
        // A group goes exactly where it's told.
        if sync.isActive { for index in aims.indices { aims[index].slack = 0 } }
        reserve?.look(at: aims)
        previews?.expect(aims.first?.time)
    }

    func next() {
        if sync.isShared { return sync.requestNext() }
        guard queue.count > 0 else { return }
        if index + 1 < queue.count { advance(to: index + 1) } else if repeatMode == .all { advance(to: 0) }
    }

    /// Goes back to the start first, and to the previous item when already near it.
    func previous() {
        if sync.isShared { return sync.requestPrevious() }
        if position > 5 || index == 0 { seek(to: 0) } else { advance(to: index - 1) }
    }

    func jump(to entry: QueueEntry) {
        guard let target = queue.firstIndex(where: { $0.id == entry.id }) else { return }
        if sync.isShared { return sync.requestItem(at: target) }
        advance(to: target)
    }

    private func advance(to target: Int, automatic: Bool = false) {
        guard queue.indices.contains(target) else { return }
        if !automatic { autoplayed = 0 }
        reportStop()
        Task { await load(target, position: automatic || queue[target].item.isAudio ? 0 : nil) }
    }

    func nextChapter() {
        guard let next = chapters.first(where: { $0.start > position + 0.5 }) else { return self.next() }
        seek(to: next.start)
    }

    func previousChapter() {
        guard let previous = chapters.last(where: { $0.start < position - 3 }) else { return seek(to: 0) }
        seek(to: previous.start)
    }

    func skipSegment() {
        guard let segment = currentSegment else { return }
        leave(segment)
    }

    private func leave(_ segment: Segment) {
        skipped.insert(segment.id ?? "")
        if segment.type == "Outro", segment.end >= duration - 5, nextEntry != nil { return next() }
        seek(to: segment.end)
    }

    @ObservationIgnored private var temporaryRate: Double?
    var effectiveSpeed: Double { temporaryRate ?? speed }

    /// SyncPlay corrections are local to the current player and never change the user's preference.
    func groupRate(_ rate: Double?) {
        guard temporaryRate != rate else { return }
        temporaryRate = rate
        if airPlay.isActive { airPlay.setSpeed(effectiveSpeed) } else { player?.setPlaybackRate(isLive ? 1 : effectiveSpeed) }
    }

    func setSpeed(_ value: Double) {
        guard !sync.isShared else { return }
        speed = min(4, max(0.25, value))
        if preferences.rememberSpeed { preferences.speed = speed }
        if airPlay.isActive { airPlay.setSpeed(speed) } else { player?.setPlaybackRate(speed) }
        nowPlaying.stateChanged()
    }

    func setVolume(_ value: Double) {
        let value = min(100, max(0, value))
        preferences.volume = value
        player?.setVolume(value)
        airPlay.setVolume(value / 100)
        if value > 0, isMuted { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        preferences.muted = muted
        player?.setMuted(muted)
        airPlay.setMuted(muted)
    }

    private func applySound() {
        guard let player else { return }
        player.setVolume(preferences.volume)
        player.setMuted(preferences.muted)
        let gain = switch preferences.normalization {
        case .off: 0.0
        case .track: entry?.item.normalizationGain ?? 0
        case .album: entry?.item.albumNormalizationGain ?? entry?.item.normalizationGain ?? 0
        }
        player.setProperty("volume-gain", to: String(format: "%.2f", min(12, max(-40, gain))))
        if preferences.rememberSpeed, speed == 1 { speed = preferences.speed }
    }

    func groupOrder(repeatMode: String?, shuffle: String?) {
        if let repeatMode, let mode = RepeatMode(rawValue: repeatMode) { self.repeatMode = mode }
        if let shuffle { isShuffled = shuffle == "Shuffle" }
    }
    func setRepeat(_ mode: RepeatMode) {
        if sync.isShared { return sync.requestRepeat(mode) }
        repeatMode = mode
        report()
    }
    func cycleRepeat() { setRepeat(repeatMode == .none ? .all : repeatMode == .all ? .one : .none) }

    func toggleShuffle() {
        if sync.isShared { return sync.requestShuffle(!isShuffled) }
        guard let current = entry else { return }
        isShuffled.toggle()
        if isShuffled {
            originalOrder = queue
            queue = [current] + queue.filter { $0.id != current.id }.shuffled()
            index = 0
        } else {
            let known = Set(originalOrder.map(\.id)), present = Set(queue.map(\.id))
            queue = originalOrder.filter { present.contains($0.id) } + queue.filter { !known.contains($0.id) }
            index = queue.firstIndex { $0.id == current.id } ?? 0
        }
    }

    func setBitrate(_ limit: Int?) {
        bitrateLimit = limit
        reload()
    }

    /// Opens the stream again at the same place, after a change that needs a new one.
    func reload(source newSource: String? = nil) {
        pickedAt = Moment()
        // Everything that was asked for at first still counts. It may have been a whole show, of which nothing is known yet.
        if newSource == nil, let retrySelection {
            if !sync.isShared || !retrySelection.receiverOnly { isMeantToPause = false }
            return retrySelection.ask()
        }
        // While something else is looked up, that's opened with the new choice anyway.
        guard isActive, lookedUp == nil || lookedUp == entry?.item.id else { return }
        reopen(newSource, paused: isPaused && error == nil)
    }

    /// The others may have gone on since the failure.
    func tryAgain() {
        if sync.canGoBack { Task { await sync.goBack() } } else { reload() }
    }

    /// Choosing or leaving a receiver starts a new wait. Finding the server again does not.
    func switchPlayer(at position: Double, paused: Bool) {
        pickedAt = Moment()
        reopen(at: position, paused: paused)
    }

    /// Only the receiver was to open what's on, and got nothing. What's open here stays, so trying again asks for the receiver alone, or goes on here once that's gone.
    func failThere(since picked: Moment, again: @escaping (Bool) -> Void) {
        pickedAt = picked
        let isTooLate = isLongAgo && !airPlay.isPaused
        airPlay.halt()
        fail(isTooLate ? "This was picked a while ago." : "This can't be opened over AirPlay.")
        retrySelection = Retry(place: nil, ask: {
            self.error = nil
            if self.airPlay.isActive { again(self.isMeantToPause) }
            else if self.isMeantToPause { self.applyPause() }
            else { self.applyPlay() }
        }, receiverOnly: true)
    }

    private func reopen(_ newSource: String? = nil, at wanted: Double? = nil, paused: Bool, unlessItPlays: Bool = false) {
        // After a failure the player's own place can be anywhere, and until something new has opened it still has the last one's.
        let place = wanted ?? (airPlay.isActive ? reachedPlace : openedID != item?.id ? nil : error == nil && position > 0 ? reachedPlace : lastPosition)
        // Until its file is known, they're still those of the last one.
        let keepTracks = source != nil && (newSource == nil || newSource == source?.id)
        Task {
            await load(index, position: place, source: newSource ?? source?.id, audio: keepTracks ? audioIndex : nil,
                       subtitle: keepTracks ? subtitleIndex ?? -1 : nil, paused: paused, since: pickedAt, keepsFallback: true, unlessItPlays: unlessItPlays) {
                // Only the receiver saw this film. Its place is newer than the one the server remembers.
                // If a player has it open, use wherever it got to instead.
                let onReceiver = !self.airPlay.isActive && self.openedID != self.item?.id ? wanted : nil
                self.reopen(newSource, at: onReceiver, paused: self.isMeantToPause, unlessItPlays: unlessItPlays)
            }
        }
    }

    func stepFrame(forward: Bool) { guard !sync.isShared else { return }; forward ? player?.stepForward() : player?.stepBackward() }

    func stop() {
        sync.stepAway()
        dropReadiness(all: true)
        cancelSelection()
        widenTask?.cancel()
        widenTask = nil
        prefetchedNextID = nil
        reportStop()
        eventTask?.cancel()
        captionTask?.cancel()
        tickTask?.cancel()
        beatTask?.cancel()
        isStreaming = false
        needsConnection = false
        askForConnection?(false)
        currentSegment = nil
        showsUpNext = false
        hasStarted = false
        if player?.pictureInPicture.isActive == true { player?.pictureInPicture.stop() }
        letGo()
        airPlay.stop()
        queue = []
        originalOrder = []
        index = 0
        item = nil
        openedID = nil
        source = nil
        // They read the file with a decoder of their own.
        previews = nil
        lookTask?.cancel()
        glide.reset()
        aim = nil
        isPreparing = false
        lookedUp = nil
        (error, failedBefore) = (nil, nil)
        showsPlayer = false
        showsLyrics = false
        bitrateLimit = nil
        fit = .fit
        if !preferences.rememberSpeed { speed = 1 }
        setSleepTimer(nil)
        keepAwake()
        nowPlaying.clear()
        if client != nil { warmSpare(after: 0.1) }
    }

    private func letGo() {
        let reserve = reserve
        self.reserve = nil
        reserved = nil
        guard let player else { reserve?.discard(); return }
        defer { self.player = nil }
        guard isVideo, showsPlayer, !airPlay.isActive, hasPicture else { player.stop(); reserve?.discard(); return }
        leaving?.player.stop()
        leaving = Leaving(player: player, position: position, duration: duration, chapters: chapters, isPaused: isPaused)
        player.pause()
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            player.stop()
            reserve?.discard()
            if leaving?.player === player { leaving = nil }
        }
    }

    // MARK: Queue editing

    func playNext(_ items: [Item]) {
        if sync.isShared { return sync.requestMore(items, next: true) }
        guard isActive else { return play(items) }
        let entries = items.map { QueueEntry(item: $0) }
        queue.insert(contentsOf: entries, at: index + 1)
        originalOrder.insert(contentsOf: entries, at: min(originalOrder.count, (originalOrder.firstIndex { $0.id == entry?.id } ?? 0) + 1))
        message = items.count == 1 ? "Playing next" : "\(items.count) items playing next"
    }

    func addToQueue(_ items: [Item]) {
        if sync.isShared { return sync.requestMore(items, next: false) }
        guard isActive else { return play(items) }
        let entries = items.map { QueueEntry(item: $0) }
        queue += entries
        originalOrder += entries
        message = items.count == 1 ? "Added to queue" : "\(items.count) items added to queue"
    }

    func remove(_ entry: QueueEntry) {
        guard let target = queue.firstIndex(where: { $0.id == entry.id }), target != index else { return }
        if sync.isShared { return sync.requestRemoval([target]) }
        queue.remove(at: target)
        originalOrder.removeAll { $0.id == entry.id }
        if target < index { index -= 1 }
    }

    func move(from offsets: IndexSet, to destination: Int) {
        if sync.isShared { return sync.requestMove(from: offsets, to: destination) }
        let current = entry?.id
        queue.move(fromOffsets: offsets, toOffset: destination)
        index = queue.firstIndex { $0.id == current } ?? index
    }

    func clearUpcoming() {
        guard index + 1 < queue.count else { return }
        if sync.isShared { return sync.requestRemoval(Array((index + 1) ..< queue.count)) }
        let removed = Set(queue[(index + 1)...].map(\.id))
        queue.removeSubrange((index + 1)...)
        originalOrder.removeAll { removed.contains($0.id) }
    }

    // MARK: Sleep timer

    func setSleepTimer(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleepTimer = timer
        guard case let .at(date, _) = timer else { return }
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            sleepTimer = nil
            applyPause()
        }
    }

    // MARK: Moving on

    private func finished() {
        guard let entry else { return }
        if isLive { return fail("This channel stopped.") }
        let reached = lastPosition
        if Self.brokeOff(at: reached, of: duration) || reserve?.isCutOff == true, !airPlay.isActive {
            // The player gives up on a server that stays away and calls it the end. It mustn't count as watched.
            guard let last = brokeOffAt, reached < last + 30 else {
                brokeOffAt = reached
                // A little earlier, as nothing can be opened at the very end of what there is.
                Task { await load(index, position: max(0, reached - 2), source: source?.id, audio: audioIndex, subtitle: subtitleIndex, keepsFallback: true) }
                return
            }
            // Songs with a wrong length are common, and the next one can play.
            if !isAudio { return fail("The rest of this video can't be read.") }
        }
        if repeatMode == .one, !sync.isActive {
            Task { await load(index, position: 0) }
            return
        }
        lastPosition = duration
        if sleepTimer == .endOfItem {
            setSleepTimer(nil)
            return closeAfterFinish()
        }
        if sync.isShared { return sync.requestNext(automatic: true) }
        let isLast = index + 1 >= queue.count
        if isLast, repeatMode != .all { return closeAfterFinish() }
        if entry.item.type == "Episode" {
            guard preferences.playNext else { return closeAfterFinish() }
            autoplayed += 1
            if preferences.stillWatchingAfter > 0, autoplayed >= preferences.stillWatchingAfter {
                reportStop()
                asksStillWatching = true
                if let next = nextEntry?.item { getReady(for: next, opens: !isInPictureInPicture, afterThis: true) }
                return
            }
        }
        advance(to: isLast ? 0 : index + 1, automatic: true)
    }

    /// Whether playback stopped well before the end. Lengths are often a little off, so the last stretch counts as the end.
    static func brokeOff(at place: Double, of duration: Double) -> Bool { duration > 0 && place < duration * 0.9 && duration - place > 20 }

    func keepWatching() {
        asksStillWatching = false
        autoplayed = 0
        advance(to: min(index + 1, queue.count - 1))
    }

    private func closeAfterFinish() {
        let wasAudio = isAudio
        reportStop()
        if wasAudio {
            // Leave the queue in place so it can be started again.
            player?.pause()
            nowPlaying.stateChanged()
        } else {
            stop()
        }
    }

    /// - Parameters:
    ///   - now: Whether it has been needed until now. It's given back only once there's plenty, or it would go back and forth.
    ///   - ahead: How many seconds are in store.
    ///   - left: How many are left of the film.
    ///   - room: How many there's room for.
    nonisolated static func needsConnection(_ now: Bool, ahead: Double, left: Double, room: Double) -> Bool {
        ahead < min(now ? 30 : 12, left - 5, room * (now ? 0.6 : 0.3))
    }

    /// The same for a channel, which never has more in store than what has been broadcast. That can be one second all the time, so it's measured by what this one usually has.
    struct ChannelStore {
        private var most = 0.0
        /// For how many seconds it still has the connection to itself. The first few show what it usually has.
        private var alone = 5.0
        /// The same for the next time it runs dry.
        private var next = 60.0
        private var hasPlayed = false

        /// Asked every half a second.
        /// - Parameter isBlamed: Whether any downloads were going on that can have been in its way.
        mutating func needsConnection(_ now: Bool, ahead: Double, isBuffering: Bool, isBlamed: Bool = true) -> Bool {
            guard !isBuffering else {
                // With so little in store it's too late when it shows. So the downloads leave it alone after that, for longer each time.
                if hasPlayed, !now, isBlamed { alone = next; next = min(next * 2, 1800) }
                return true
            }
            hasPlayed = true
            alone = max(0, alone - 0.5)
            // One that has less from now on gets by with that as well after a minute. A receiver can also stop saying how much it has.
            most = max(ahead, most < 0.2 ? 0 : most * 0.99)
            return alone > 0 || max(0, ahead) < min(now ? 8 : 4, most * (now ? 0.6 : 0.25))
        }

        /// It was paused, and it's nobody's fault that it has to be loaded again.
        mutating func stopped() { hasPlayed = false }
    }

    /// The same for a film on a receiver. Some never have much in store, and some don't even say how much, so nobody can wait until it's plenty.
    struct ReceiverStore {
        /// For how many seconds it still has the connection to itself, and the same for the next time.
        private var alone = 60.0, next = 60.0
        /// The most it had in that time. Once that's over, it's taken for all that it ever has, and the downloads go on whatever it has by then.
        private var most = 0.0, room = Double.infinity
        /// For how many seconds it has played without a stop.
        private var played = 0.0

        /// Asked every half a second.
        /// - Parameters:
        ///   - least: With fewer seconds than that in store nothing may be in its way, however long that takes.
        ///   - isBlamed: Whether any downloads were going on that can have been in its way.
        mutating func needsConnection(_ now: Bool, ahead: Double, left: Double, room: Double, least: Double = 0, isBuffering: Bool, isBlamed: Bool = true) -> Bool {
            guard !isBuffering else {
                // The downloads were in its way, so they leave it alone for longer from now on.
                if !now, played > 5, isBlamed { next = min(next * 2, 1800) }
                (alone, most, self.room, played) = (next, 0, .infinity, 0)
                return true
            }
            played += 0.5
            if now { most = max(most, ahead); if ahead >= least { alone = max(0, alone - 0.5) } }
            if alone == 0 { self.room = most }
            let needs = alone > 0 && PlaybackManager.needsConnection(now, ahead: ahead, left: left, room: min(room, self.room))
            if !needs { (alone, most) = (next, 0) }
            return needs
        }

        /// It was paused or moved, and it's nobody's fault that it has to be loaded again.
        mutating func stopped() { played = 0 }
    }

    /// Whether a film has too little in store.
    /// - Parameter converted: The rule for one that the server converts. It may do that hardly faster than it's watched, and then more never comes, however fast the connection is.
    nonisolated static func needsConnection(_ now: Bool, method: PlayMethod, converted: inout ReceiverStore, ahead: Double, left: Double, room: Double, isBuffering: Bool, isBlamed: Bool = true, bytesAhead: Int64 = 0, limit: Int64 = .max) -> Bool {
        // In a high bitrate scene the player can fill its byte allowance with just a few seconds of video.
        if !isBuffering, bytesAhead >= limit / 10 * 9 { return false }
        if method != .direct { return converted.needsConnection(now, ahead: ahead, left: left, room: room, least: 15, isBuffering: isBuffering, isBlamed: isBlamed) }
        return isBuffering || needsConnection(now, ahead: ahead, left: left, room: room)
    }

    /// How many seconds are in store.
    var stored: Double { bufferedEnd - position }
    /// How many there's room for. Nobody knows that of what the server makes of it, but it's less than the original.
    var mostStored: Double {
        func seconds(_ bytes: Int64) -> Double? { source?.bitrate.map { Double(bytes) * 8 / Double(max(1, $0)) } }
        guard method == .direct else { return 60 }
        guard !airPlay.isActive, let reserve else { return seconds(Self.cacheBytes) ?? 60 }
        // Waiting for more than what it ever keeps would hold the downloads back for the whole film.
        let own = min(Self.littleAhead, seconds(Self.littleCache) ?? Self.littleAhead)
        return max(own, reserve.span)
    }

    /// Whether what was opened last can still play. An album that can't be opened doesn't end the video in the small window, or on a receiver.
    private var goesOn: Bool {
        guard error == nil || isElsewhere else { return false }
        if airPlay.isActive { return error == nil || airPlay.player.currentItem != nil }
        switch player?.state {
        case .playing, .buffering, .seeking: return true
        case .loading, .ready, .paused: return error == nil
        default: return false
        }
    }

    /// A video that's open and comes from the server. A receiver fetches even a downloaded one from there.
    private var isOnLine: Bool { !isPreparing && isVideo && (isStreaming || airPlay.isActive) && !asksStillWatching && goesOn }

    /// Somebody went somewhere and waits for the picture, or has a hand on the timeline. That's in a hurry even when the film is paused.
    private var isLooking: Bool { isOnLine && !isLive && !airPlay.isActive && (aim != nil || player?.state == .seeking || Reserve.now - max(lastLook, wentAt) < 2) }

    /// Nobody who waits for a picture should have to wait until this is looked at again.
    private func makeWay() { if !isLive, !needsConnection { checkConnection() } }

    /// A video that comes from the server is being opened. A group may never answer whoever asked it for one, so that doesn't count for good.
    private var isOnItsWay: Bool {
        guard isPreparing, error == nil, openingSeconds < 180 else { return false }
        if isVideo, isStreaming || airPlay.isActive { return true }
        // Nothing else was on, so nobody would look again if a group stayed silent.
        guard !sync.isActive, let item, item.isVideo || item.isChannel else { return false }
        return Downloads.shared.file(for: item.id) == nil
    }

    private func checkConnection() {
        // What it's sent to next can be another one, and nothing was in its way until then.
        if !airPlay.isActive { receiver = .init() }
        // Either has to load a channel anew, and what the one before had in store says nothing about the other.
        if airPlay.isActive != (lastThere != nil) { channel = .init() }
        let place = airPlay.isActive ? airPlay.position : nil
        // It can be moved with a remote control of its own.
        if let place, let lastThere, abs(place - lastThere) > 3 { receiver.stopped() }
        lastThere = place
        // One that's paused or over has time.
        if isOnLine, !isPaused { isShort = measure() } else { isShort = false; channel.stopped(); receiver.stopped(); converted.stopped() }
        needsConnection = isShort || isLooking || isOnItsWay
        askForConnection?(needsConnection)
    }

    /// Whether what's on has too little in store.
    private func measure() -> Bool {
        let left = duration - position, isBlamed = Downloads.shared.takesConnection
        if isLive {
            // Somebody went somewhere in it.
            if !airPlay.isActive, aim != nil || player?.state == .seeking { channel.stopped() }
            return channel.needsConnection(isShort, ahead: stored, isBuffering: isBuffering, isBlamed: isBlamed)
        }
        if airPlay.isActive { return receiver.needsConnection(isShort, ahead: stored, left: left, room: mostStored, isBuffering: isBuffering, isBlamed: isBlamed) }
        if isLooking { converted.stopped() }
        return Self.needsConnection(isShort, method: method, converted: &converted, ahead: stored, left: left, room: mostStored, isBuffering: isBuffering, isBlamed: isBlamed,
                                    bytesAhead: currentBuffer?.bytesAhead ?? 0, limit: playerLimit)
    }

    private func startTicking() {
        checkConnection()
        beatTask?.cancel()
        beatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.beat()
                let fast = !self.hasStarted || self.resumed.early
                try? await Task.sleep(for: .milliseconds(fast ? 25 : 200))
            }
        }
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.tick()
            }
        }
    }

    /// Remembers where playback is. A player that has stopped gives the length as its place, wherever it got to.
    private func notePlace() {
        // When something else couldn't be opened, the player still has the place from long before.
        if error != nil, isPaused { return }
        let time = position
        // It's nought once something else has been picked. Whoever then picks a third thing hasn't gone back to the start of the first.
        guard time > 0, airPlay.isActive || player?.state != .ended else { return }
        if hasStarted, !resumed.early {
            // The small window has buttons of its own that go back.
            if time < resumed.seen - 1 { resumed.place = 0 }
            resumed.seen = time
        }
        lastPosition = reachedPlace
        if time > resumed.place + 1 { resumed.place = 0 }
    }

    /// Where someone has got to. A film that starts a little early hasn't lost the place it was left at. Otherwise it would go back
    /// every time it's opened and closed again.
    var reachedPlace: Double { seeks == resumed.seeks && !showsStaleFrame ? max(position, resumed.place) : position }

    private func tick() {
        updateAwake()
        // A server that can't convert something may only ever answer with errors, which the player keeps skipping past.
        if isActive, isPreparing, error == nil, !airPlay.isActive, let openedAt, Date().timeIntervalSince(openedAt) > patience {
            self.openedAt = nil
            recover(from: "The server didn't send anything to play.")
        }
        openingSeconds = isPreparing ? openingSeconds + 0.5 : 0
        checkConnection()
        guard isActive, !isPreparing, !airPlay.isActive || error == nil else { return }
        let time = position
        if isLive, Date().timeIntervalSince(clock) >= 15 {
            clock = .now
            if let end = program?.programEnd, end < clock { refreshProgram() }
        }
        notePlace()
        if airPlay.isActive, !reportedStart, error == nil, time > 0 { reportStart() }
        if !isPaused, Date().timeIntervalSince(lastReport) >= 10 { report() }
        guard !isPaused, !sync.isActive else { return }
        for segment in segments where time >= segment.start && time < segment.end - 1 && !skipped.contains(segment.id ?? "") {
            guard preferences.segmentActions[segment.type ?? ""] == .skip, !wasOver(segment) else { continue }
            leave(segment)
            break
        }
    }

    /// Finds out what a channel shows next once a programme ends.
    private func refreshProgram() {
        guard let client, let id = item?.id else { return }
        let generation = loadGeneration
        Task {
            guard let fresh = try? await client.item(id), generation == loadGeneration else { return }
            item?.currentProgram = fresh.currentProgram
            nowPlaying.itemChanged()
        }
    }

    // MARK: Tracks

    private func chooseTracks(in source: MediaSource, audio: Int?, subtitle: Int?) {
        (audioIndex, subtitleIndex) = Self.tracks(in: source, audio: audio, subtitle: subtitle, like: userTracks)
    }

    private static func tracks(in source: MediaSource, audio: Int?, subtitle: Int?, like picked: UserTracks?) -> (audio: Int?, subtitle: Int?) {
        let heard = audio ?? match(picked?.audio, in: source.audio) ?? source.defaultAudioStreamIndex ?? source.audio.first?.index
        if let subtitle { return (heard, subtitle >= 0 ? subtitle : nil) }
        if picked?.subtitlesOff == true { return (heard, nil) }
        let standard = source.defaultSubtitleStreamIndex.flatMap { $0 >= 0 ? $0 : nil }
        return (heard, match(picked?.subtitle, in: source.subtitles) ?? standard)
    }

    /// Says which tracks are wanted while the file is still being opened. mpv would otherwise pick its own, and read the same stretch again once it's told.
    private func name(_ tracks: (audio: Int?, subtitle: Int?), of source: MediaSource, to player: MPVPlayer) {
        player.setProperty("secondary-sid", to: "no")
        player.setProperty("aid", to: Self.place(of: tracks.audio, in: source.audio).map { "\($0 + 1)" } ?? "auto")
        // Subtitles in a file of their own are added later, and so is a second track of them.
        player.setProperty("sid", to: Self.place(of: tracks.subtitle, in: source.subtitles).map { "\($0 + 1)" } ?? "no")
    }

    /// Finds the closest track in another episode: same language and title, then same language.
    static func match(_ wanted: MediaStream?, in streams: [MediaStream]) -> Int? {
        guard let wanted else { return nil }
        let sameLanguage = streams.filter { $0.language == wanted.language }
        let kind = sameLanguage.filter { ($0.isForced ?? false) == (wanted.isForced ?? false) && ($0.isHearingImpaired ?? false) == (wanted.isHearingImpaired ?? false) }
        return (kind.first { $0.title == wanted.title && $0.codec == wanted.codec } ?? kind.first { $0.title == wanted.title } ?? kind.first ?? sameLanguage.first)?.index
    }

    private func applyTracksIfReady() {
        guard !tracksApplied, lookedUp == nil, let player, !player.mediaInformation.tracks.isEmpty else { return }
        tracksApplied = true
        if method == .direct {
            if let id = trackID(for: audioIndex, type: .audio), player.audioTracks.first(where: \.isSelected)?.id != id { player.selectTrack(id) }
        }
        applySubtitle(subtitleIndex, role: .primary)
        if secondSubtitleIndex != nil { applySubtitle(secondSubtitleIndex, role: .secondary) }
        if audioDelay != 0 { player.setAudioDelay(.seconds(audioDelay)) }
        if subtitleDelay != 0 { player.setSubtitleDelay(.seconds(subtitleDelay)) }
        applyFit()
    }

    /// Pairs the server's stream with mpv's track by position, because the two number them differently.
    private func trackID(for index: Int?, type: MPVTrackType) -> MPVMediaTrackIdentifier? {
        guard let source, let player else { return nil }
        let tracks = (type == .audio ? player.audioTracks : player.subtitleTracks).filter { !$0.isExternal }
        guard let place = Self.place(of: index, in: type == .audio ? source.audio : source.subtitles), tracks.indices.contains(place) else { return nil }
        return tracks[place].id
    }

    /// Where a stream comes among those of its kind in the file.
    private static func place(of index: Int?, in streams: [MediaStream]) -> Int? {
        guard let index else { return nil }
        return streams.filter { $0.isExternal != true }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }.firstIndex { $0.index == index }
    }

    func selectAudio(_ index: Int) {
        guard index != audioIndex, let source else { return }
        audioIndex = index
        audioPicks += 1
        if userTracks == nil { userTracks = UserTracks() }
        userTracks?.audio = source.audio.first { $0.index == index }
        if airPlay.isActive || method != .direct { reload() } else if let id = trackID(for: index, type: .audio) { player?.selectTrack(id) }
        report()
    }

    func selectSubtitle(_ index: Int?) {
        guard index != subtitleIndex, let source else { return }
        let old = source.subtitles.first { $0.index == subtitleIndex }
        subtitleIndex = index
        subtitlePicks += 1
        if userTracks == nil { userTracks = UserTracks() }
        userTracks?.subtitle = source.subtitles.first { $0.index == index }
        userTracks?.subtitlesOff = index == nil
        let new = source.subtitles.first { $0.index == index }
        // Burnt-in subtitles are part of the transcoded picture, so changing them needs a new stream.
        if airPlay.isActive || (method != .direct && [old, new].contains { $0?.deliveryMethod == "Encode" || ($0 != nil && preferences.burnInSubtitles) }) {
            reload()
        } else {
            applySubtitle(index, role: .primary)
        }
        report()
    }

    func selectSecondSubtitle(_ index: Int?) {
        secondSubtitleIndex = index
        applySubtitle(index, role: .secondary)
    }

    private func applySubtitle(_ index: Int?, role: MPVSubtitleRole) {
        guard let player, let source else { return }
        noteText()
        let isShown = role == .primary && index == shownSubtitle
        if role == .primary { shownSubtitle = nil }
        guard let index, let stream = source.subtitles.first(where: { $0.index == index }) else {
            player.selectSubtitle(nil, for: role)
            if role == .primary { captions = TextSubtitleSnapshot() }
            return
        }
        if method == .direct, stream.isExternal != true, let id = trackID(for: index, type: .subtitle) {
            player.selectSubtitle(id, for: role)
            if role == .primary { shownSubtitle = index }
            // One that's only switched on now has mpv read from ten seconds further back, and a film that may start early would start there. So it's told the place once more.
            if !isShown, resumed.early, seeks == resumed.seeks, !hasPicture { player.setProperty("time-pos", to: "\(resumed.place)") }
            return
        }
        if stream.deliveryMethod == "Encode" { return }
        let key = "subtitle-\(index)"
        if let loaded = player.subtitleTracks.first(where: { $0.clientID == key }) {
            player.selectSubtitle(loaded.id, for: role)
            return
        }
        guard let url = subtitleURL(stream, source: source) else { return }
        let track = MPVExternalTrack(url: url, type: .subtitle, clientID: key, title: stream.title, language: stream.language,
                                     selection: role == .primary ? .selected : .secondarySubtitle)
        Task {
            do { _ = try await player.loadExternalTrack(track) } catch is CancellationError {
            } catch {
                NSLog("Bloom: subtitle failed: %@", error.localizedDescription)
                message = "Those subtitles couldn't be loaded."
            }
        }
    }

    func subtitleURL(_ stream: MediaStream, source: MediaSource) -> URL? {
        guard let id = entry?.item.id, let index = stream.index else { return nil }
        if isOffline || isConverted || !isStreaming, let file = Downloads.shared.subtitle(index, for: id) { return file }
        guard !isOffline, let client = streamClient else { return nil }
        if let path = stream.deliveryUrl, !path.isEmpty { return client.resolve(path) }
        return client.url("/Videos/\(id)/\(source.id ?? id)/Subtitles/\(index)/0/Stream.\(stream.fileFormat)", ["ApiKey": client.token])
    }

    func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = (seconds * 10).rounded() / 10
        player?.setSubtitleDelay(.seconds(subtitleDelay))
    }

    func setAudioDelay(_ seconds: Double) {
        audioDelay = (seconds * 20).rounded() / 20
        player?.setAudioDelay(.seconds(audioDelay))
    }

    /// Adds a subtitle file from this device.
    func addSubtitleFile(_ url: URL) {
        subtitleIndex = nil
        player?.loadExternalSubtitle(url)
    }

    /// Reads the item's streams again after subtitles are downloaded to the server.
    @discardableResult
    func refreshStreams(selectNewSubtitle: Bool) async -> Bool {
        guard let client, let id = entry?.item.id, let old = source else { return false }
        let known = Set(old.subtitles.compactMap(\.path))
        guard let fresh = try? await client.item(id), let updated = fresh.mediaSources?.first(where: { $0.id == old.id }) else { return false }
        // A smaller copy has its own picture and sound. Only what was added beside the original is new to it.
        source?.mediaStreams = isConverted ? (old.mediaStreams ?? []) + updated.subtitles.filter { $0.isExternal == true && !known.contains($0.path ?? "") } : updated.mediaStreams
        guard selectNewSubtitle, let added = updated.subtitles.first(where: { $0.isExternal == true && !known.contains($0.path ?? "") }) else { return false }
        selectSubtitle(added.index)
        return true
    }

    func applyFit() {
        guard let player else { return }
        player.setProperty("keepaspect", to: fit == .stretch ? "no" : "yes")
        player.setProperty("panscan", to: fit == .fill ? "1" : "0")
        player.videoGravity = switch fit { case .fit: .resizeAspect; case .fill: .resizeAspectFill; case .stretch: .resize }
    }

    // MARK: Reporting to the server

    private struct Report: Encodable, Sendable {
        struct Entry: Encodable, Sendable { var id: String; var playlistItemId: String }
        var itemId: String
        var mediaSourceId: String?
        var playSessionId: String?
        var liveStreamId: String?
        var positionTicks: Int64
        var isPaused: Bool?
        var isMuted: Bool?
        var canSeek: Bool?
        var volumeLevel: Int?
        var audioStreamIndex: Int?
        var subtitleStreamIndex: Int?
        var playMethod: String?
        var repeatMode: String?
        var playbackOrder: String?
        var playlistItemId: String?
        var nowPlayingQueue: [Entry]?
    }

    private func makeReport(full: Bool) -> Report? {
        guard let entry, let source else { return nil }
        var report = Report(itemId: entry.item.id, mediaSourceId: source.id, playSessionId: playSession, liveStreamId: source.liveStreamId,
                            positionTicks: Int64(lastPosition * ticksPerSecond), playlistItemId: "playlistItem\(index)")
        if full {
            // The last one was paused for the one that's being looked up.
            report.isPaused = isPaused || showsStaleFrame
            report.isMuted = isMuted
            report.canSeek = !isLive
            report.volumeLevel = Int(volume)
            report.audioStreamIndex = audioIndex
            report.subtitleStreamIndex = subtitleIndex ?? -1
            report.playMethod = method.rawValue
            report.repeatMode = repeatMode.rawValue
            report.playbackOrder = isShuffled ? "Shuffle" : "Default"
            report.nowPlayingQueue = queue.prefix(200).enumerated().map { .init(id: $1.item.id, playlistItemId: "playlistItem\($0)") }
        }
        return report
    }

    private func send(_ path: String, _ report: Report?) {
        guard let client, let report else { return }
        Task { try? await client.post(path, body: report) }
    }

    private func reportStart() {
        guard !reportedStart, source != nil else { return }
        reportedStart = true
        lastReport = .now
        send("/Sessions/Playing", makeReport(full: true))
        if let item { onStart?(item) }
    }

    func report() {
        guard reportedStart else { return }
        lastReport = .now
        notePlace()
        send("/Sessions/Playing/Progress", makeReport(full: true))
        nowPlaying.stateChanged()
    }

    /// What was last closed here, and when.
    @ObservationIgnored private var stopped: (id: String, date: Date)?

    /// Saves the resume point. Safe to call more than once.
    func reportStop() {
        let opener = opening?.at
        opening = nil
        guard reportedStart, let client, let report = makeReport(full: false) else {
            // A channel that's left before its picture came was opened all the same.
            if let opener, let source { Task { await close(source, at: opener) } }
            return
        }
        reportedStart = false
        let transcoding = method != .direct, session = playSession, tuner = source
        stopped = (report.itemId, .now)
        let id = report.itemId, place = lastPosition, isFinished = duration > 0 && lastPosition > duration * 0.9
        let last = item?.id == id ? item : entry?.item
        Task {
            var known: Item?
            do {
                try await client.post("/Sessions/Playing/Stopped", body: report)
                known = last
                // The server takes a while over this, and forgets what has begun since.
                self.report()
            }
            catch let error as JellyfinError where error == .unreachable || error == .blocked { Downloads.shared.keepPlace(place, of: id, isFinished: isFinished) } catch {}
            if transcoding, let session {
                _ = try? await client.data("DELETE", "/Videos/ActiveEncodings", ["deviceId": client.deviceID, "playSessionId": session])
            }
            if let tuner { await close(tuner, at: opener ?? client) }
            onLibraryChange?(known)
        }
    }

    /// Waits for the last report to go out before the app quits.
    func finishBeforeQuitting() async {
        guard reportedStart, let client, let report = makeReport(full: false) else { return }
        reportedStart = false
        try? await client.post("/Sessions/Playing/Stopped", body: report)
    }

    /// Whether something plays or is about to. Whoever fell asleep won't answer a question or an error, so those don't count.
    private var needsAwake: Bool {
        // A video that can't be opened again, as with another quality, plays on in the small window as it is.
        guard isActive, !asksStillWatching, error == nil || !showsPlayer && [.playing, .buffering, .seeking].contains(player?.state) else { return false }
        // Without a source the next one is still being looked up, while the last one may have just said that it's paused.
        if isPreparing || source == nil || sync.goesOn { return true }
        return !isPaused && (airPlay.isActive || player?.state != .ended)
    }

    private func keepAwake() {
        #if !os(macOS)
        AudioSession.set(active: isActive, video: !isAudio)
        #endif
        updateAwake()
    }

    /// Also called twice a second, so that nothing that stops playback has to remember to let go.
    private func updateAwake() {
        // With music, or the video on another screen, this one may go dark.
        let needsScreen = needsAwake && !isAudio && !airPlay.isActive
        let options: ProcessInfo.ActivityOptions? = needsScreen ? [.userInitiated, .idleDisplaySleepDisabled]
            : needsAwake ? .userInitiatedAllowingIdleSystemSleep.union(.idleSystemSleepDisabled) : nil
        guard options != activity?.options else { return }
        if let activity { ProcessInfo.processInfo.endActivity(activity.token) }
        activity = options.map { ($0, ProcessInfo.processInfo.beginActivity(options: $0, reason: "Playing media")) }
        #if !os(macOS)
        UIApplication.shared.isIdleTimerDisabled = needsScreen
        #endif
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension JellyfinClient {
    /// Whether the server is on this network, which decides between the home and away quality settings.
    func isOnLocalNetwork() async -> Bool {
        guard let host = base.host() else { return true }
        return await Task.detached {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &list) == 0 else { return true }
            defer { freeaddrinfo(list) }
            var current = list
            while let entry = current {
                defer { current = entry.pointee.ai_next }
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                if Self.isPrivate(String(cString: name)) { return true }
            }
            return false
        }.value
    }

    static func isPrivate(_ address: String) -> Bool {
        if address == "::1" || address.hasPrefix("fe80") || address.hasPrefix("fd") || address.hasPrefix("fc") { return true }
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16 ... 31).contains(parts[1]))
    }
}
