// Plays a queue of videos or music, and keeps the server informed.
import { batch, computed, effect, signal } from '@preact/signals'
import { ServerError, type Client } from '../api/client'
import { audioOf, date, isAudio, isChannel, isMissing, isPlayableFolder, isProgram, isVideo, resumePosition, runtime, subtitlesOf, videoOf } from '../api/item'
import { TICKS, type Chapter, type Item, type Lyrics, type MediaSource, type MediaStream, type PlaybackInfo, type Segment, type UserConfiguration } from '../api/types'
import { client } from '../state/accounts'
import { companions, fileOf, rememberDownload, savedFile, streaming } from '../state/downloads'
import { change, settings } from '../state/preferences'
import { isIOS } from '../state/device'
import { Engine } from './engine'
import { Film } from './film'
import { Readiness, type Way } from './ready'
import { STUCK } from './pulse'
import { abilities, askAgain, canDraw, deviceProfile, isOpened, isRead as isReadHere } from './profile'
import { build, shuffled as shuffle } from './queue'
import { sync } from './syncplay'

export interface QueueEntry {
  key: number
  item: Item
  /** Trailers and other clips played before a film, which don't belong in the list. */
  isIntro?: boolean
}
export type Repeat = 'RepeatNone' | 'RepeatAll' | 'RepeatOne'
export type Method = 'DirectPlay' | 'DirectStream' | 'Transcode'
export type Fit = 'fit' | 'fill' | 'stretch'
export type SleepTimer = { at: number; minutes: number } | 'end' | null
interface LoadOptions { position?: number; source?: string; audio?: number; /** -1 for none */ subtitle?: number; isPaused?: boolean; keepsFallback?: boolean; /** Since when the server can't be reached for it. */ awaySince?: number }
interface PlayOptions { from?: number; source?: string; shuffled?: boolean }

export const engine = new Engine()
export const localMedia = signal<{ file: string; subtitles: Record<string, string> } | null>(null)
function releaseFile() {
  const current = localMedia.peek()
  if (current) for (const url of [current.file, ...Object.values(current.subtitles)]) URL.revokeObjectURL(url)
  localMedia.value = null
}

let keys = 0
const entryOf = (item: Item, isIntro = false): QueueEntry => ({ key: ++keys, item, isIntro })

// MARK: What the interface reads

const queue = signal<QueueEntry[]>([]), index = signal(0)
/** The current item with its chapters, streams and artwork. */
const item = signal<Item | null>(null)
const source = signal<MediaSource | null>(null), method = signal<Method>('DirectPlay')
const error = signal<string | null>(null)
/** True from choosing something until its first frame. */
const isPreparing = signal(false), hasStarted = signal(false), hasPicture = signal(false)
const isPaused = signal(true), isWaiting = signal(false)
/** The place in seconds, a few times a second. `playback.now()` is exact. */
const position = signal(0), loadedTo = signal(0)
const segments = signal<Segment[]>([]), lyrics = signal<Lyrics | null>(null)
const audioIndex = signal<number | null>(null), subtitleIndex = signal<number | null>(null), secondSubtitleIndex = signal<number | null>(null)
const audioDelay = signal(0), subtitleDelay = signal(0)
const speed = signal(1), repeat = signal<Repeat>('RepeatNone'), isShuffled = signal(false)
const bitrateLimit = signal<number | null>(null), fit = signal<Fit>('fit'), sleepTimer = signal<SleepTimer>(null)
const asksStillWatching = signal(false)
/** Hides the card with the next episode for the current one. */
const dismissedUpNext = signal(false)
/** The intro, recap or credits that should offer a button to skip them. */
const currentSegment = signal<Segment | null>(null)
const showsUpNext = signal(false)
/** Whether the video fills the window. It carries on in the browser's small window when it doesn't. */
const showsPlayer = signal(false), isSmall = signal(false)
const message = signal<string | null>(null)
const minute = signal(Date.now())
/** The browser wants a click before it makes a sound. */
const isBlocked = signal(false)
/** Someone paused it before it was open, so it opens and stands still. */
const isHeld = signal(false)

const entry = computed(() => queue.value[index.value] ?? null)
const isActive = computed(() => entry.value !== null)
const isMusic = computed(() => !!entry.value && isAudio(entry.value.item))
const isFilm = computed(() => isActive.value && !isMusic.value)
/** Whether the server keeps where it stopped. It doesn't for songs, and a channel only goes on. */
const hasPlace = () => !isLive.value && (!isMusic.value || entry.value?.item.Type === 'AudioBook')
const isLive = computed(() => (entry.value ? isChannel(entry.value.item) : false))
/** A channel can't run ahead of itself, and a group watches at the usual speed: the server counts on that, and others would be left behind. */
const canChangeSpeed = computed(() => !isLive.value && !sync.isShared.value)
/** How fast it really plays. What someone chose is there again once they're on their own. */
const pace = computed(() => (canChangeSpeed.value ? speed.value : 1))
/** Whether to offer Play. Between two songs nothing plays either, but nobody has paused it. */
const isHalted = computed(() => isPaused.value && (!isPreparing.value || isHeld.value))
/** A recording that's still being made, which gets longer while it plays. */
const isGrowing = computed(() => !isLive.value && source.value?.IsInfiniteStream === true)
/** How long the browser says it is, for what the server has no length for. */
const measured = signal(0)
/** What a live channel is showing, and how far it's through that. */
const program = computed(() => (isLive.value ? item.value?.CurrentProgram ?? null : null))
const programProgress = computed(() => {
  const start = date(program.value?.StartDate)?.getTime(), end = date(program.value?.EndDate)?.getTime()
  return start && end && end > start ? Math.min(1, Math.max(0, (minute.value - start) / (end - start))) : 1
})
/** Another version of the same film can be longer or shorter than the item says. */
const duration = computed(() => (isGrowing.value ? 0 : source.value?.RunTimeTicks ? source.value.RunTimeTicks / TICKS : item.value ? runtime(item.value) : 0) || measured.value)
const chapters = computed<Chapter[]>(() => item.value?.Chapters ?? [])
const next = computed(() => queue.value[index.value + 1] ?? null)
const hasNext = computed(() => !!next.value || repeat.value === 'RepeatAll'), hasPrevious = computed(() => index.value > 0)

// MARK: What only this file needs

let session: string | null = null, original: QueueEntry[] = []
/** Whose account it was opened with. Someone else may be in front by the time it's closed. */
let opener: Client | null = null
/** Whose account the last thing was asked for with, whether or not it's open yet. */
let asker: Client | null = null
/** What the server does for what's on until it's told to stop. */
interface Held { owner: Client; session: string | null; /** A channel, which everyone who watches it shares. */ stream: string | null; encodes: boolean }
let held: Held | null = null
/** The last thing that was said about something that stopped. */
let told: Promise<unknown> = Promise.resolve()
let generation = 0, seeks = 0, openedId: string | null = null, openedAt = 0
let autoplayed = 0, hasReported = false, lastReport = 0, lastPosition = 0
/** It was paused for so long that the server took it for closed, and kept the place itself. */
let isForgotten = false
let fallback = 0, wasReopened = false, isRecovering = false, brokeOffAt: number | null = null, lostAt: number | null = null
/** It was opened to stand still at its place, and not to play. */
let opensPaused = false
/** The server always makes a recording that's still going from its beginning. This is where to go on, once it has come that far. */
let goesOnAt: number | null = null
let skipped = new Set<string>()
/** The tracks someone picked, carried over to the next episode. */
let picked: { audio?: MediaStream; subtitle?: MediaStream; noSubtitles?: boolean } | null = null
let isAtHome = true, lastStopped: { id: string; at: number } | null = null
let sleepClock = 0, beat = 0, retry = 0

const start = (segment: Segment) => (segment.StartTicks ?? 0) / TICKS, end = (segment: Segment) => (segment.EndTicks ?? 0) / TICKS
const now = () => (openedId === item.value?.Id && engine.isOpen ? engine.time : 0)
const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

function fail(text: string, isKnown = false) {
  // Cancel the group's wait before the buffering observer can report a successful recovery.
  sync.playbackFailed()
  isPreparing.value = false
  error.value = text
  if (openedId !== item.value?.Id) engine.close()
  if (!showsPlayer.value && !isKnown) message.value = text
}

/** How long music waits before it asks a server again that was away. */
export const patience = { seconds: 5 }

/** What was chosen never got as far as the queue, so there's nothing to show it in. */
function failBefore(text: string) {
  if (isFilm.value) stop()
  batch(() => { isPreparing.value = false; showsPlayer.value = false; item.value = entry.value?.item ?? null; message.value = text })
}

// MARK: Starting

/** Plays an item. Folders play what's in them, and an episode brings the rest of its show along. */
async function play(chosen: Item, { from, source: version, shuffled = false }: PlayOptions = {}) {
  const owner = client.value
  if (!owner) return
  engine.unlock()
  error.value = null
  isHeld.value = false
  const mine = ++generation
  if (isVideo(chosen) || isChannel(chosen) || ['Series', 'Season'].includes(chosen.Type ?? '')) prepare(chosen)
  try {
    const known = !shuffled ? readiness.known(owner, chosen) : undefined
    const isDirect = !shuffled && !sync.isActive.value && !chosen.IsFolder && !isPlayableFolder(chosen)
    const needsWiden = chosen.Type === 'Episode' && !!chosen.SeriesId || isChannel(chosen) || isProgram(chosen) || ((chosen.Type === 'Movie' || chosen.Type === 'Video') && (chosen.PartCount ?? 1) > 1)
    if (isDirect && savedFile(owner, chosen.Id, version)) {
      const list = companions(chosen)
      await begin(list, list.findIndex((one) => one.Id === chosen.Id), { position: from, source: version }, false, undefined, needsWiden && navigator.onLine ? build(owner, chosen, false) : undefined)
      return
    }
    if (isDirect && !known?.resolvedQueue) {
      const alone: Item = isProgram(chosen) && chosen.ChannelId ? { Id: chosen.ChannelId, Name: chosen.ChannelName, Type: 'TvChannel' } as Item : chosen
      const widening = needsWiden ? (known?.queue ?? build(owner, chosen, false)) : undefined
      await begin([alone], 0, { position: from, source: version }, false, undefined, widening)
      return
    }
    const { items, start } = known?.resolvedQueue || (!shuffled && await known?.queue) || await build(owner, chosen, shuffled)
    if (mine !== generation) return
    if (!items.length) return failBefore("There's nothing to play here.")
    await begin(items, start, { position: from, source: version }, shuffled)
  } catch (problem) { if (mine === generation) failBefore((problem as Error).message) }
}

/** Plays a list as it stands, such as the songs of an album. */
async function playList(items: Item[], at = 0, { from, shuffled = false, rest }: PlayOptions & { /** The whole list, when these are only a part of it. */ rest?: Promise<Item[]> } = {}) {
  if (!items[at]) return
  engine.unlock()
  error.value = null
  isHeld.value = false
  const mine = ++generation
  if (isSmall.value && !isAudio(items[at])) leaveSmall()
  const list = !shuffled ? items : at === 0 ? shuffle(items) : [items[at], ...shuffle(items.filter((_, i) => i !== at))]
  const started = begin(list, shuffled ? 0 : at, { position: from }, shuffled, shuffled ? items : undefined), here = lists
  rest?.then((all) => { if (here === lists) widen(items, all) }, () => { if (here === lists) message.value = "The rest of the list couldn't be loaded" })
  try { await started } catch (problem) { if (mine === generation) failBefore((problem as Error).message) }
}

/** Shows the player at once, while the server is still asked. */
function prepare(chosen: Item) {
  if (openedId && openedId !== chosen.Id) { lastPosition = now(); engine.pause() }
  // Only the next episode goes on in the small window by itself.
  if (isSmall.value) leaveSmall()
  // How long it takes only counts from when it's open.
  openedAt = 0
  batch(() => {
    isPreparing.value = true
    showsPlayer.value = true
    if (entry.value?.item.Id !== chosen.Id && (isVideo(chosen) || isChannel(chosen))) item.value = chosen
  })
}

/** Goes up with every new list, and when what comes next is cleared. */
let lists = 0
async function begin(items: Item[], at: number, options: LoadOptions, shuffled: boolean, inOrder?: Item[], widening?: Promise<{ items: Item[]; start: number } | null>) {
  lists++
  const here = lists
  reportStop()
  const mine = generation, entries = items.map((one) => entryOf(one)), film = items[at]
  original = inOrder ? inOrder.flatMap((one) => entries.find((other) => other.item.Id === one.Id) ?? []) : entries
  isShuffled.value = shuffled
  const signedIn = client.peek()
  if (signedIn && !savedFile(signedIn, film.Id) && settings.value.cinemaMode && film.Type === 'Movie' && (options.position ?? resumePosition(film)) === 0) {
    const owner = client.value!, intros = await (readiness.known(owner, film)?.intros ?? owner.intros(film.Id).catch(() => []))
    if (mine !== generation) return
    entries.splice(at, 0, ...intros.map((one) => entryOf(one, true)))
  }
  if (sync.isActive.value && await sync.setQueue(entries.map((one) => one.item.Id), at, options.position ?? resumePosition(entries[at].item))) return
  if (mine !== generation) return
  queue.value = entries
  if (widening) {
    widening.then((built) => {
      if (built && built.items.length > 1 && here === lists && !sync.isActive.value && !isShuffled.value) widen(items, built.items)
    }, () => {})
  }
  autoplayed = 0
  picked = null
  // Music goes on repeating from one album to the next. Anything else ends unless someone says otherwise, and a book has no button to say it with.
  if (!isMusicItem(entries[at].item) || entries[at].item.Type === 'AudioBook') repeat.value = 'RepeatNone'
  if (settings.value.openFullScreen && !isMusicItem(entries[at].item)) goFullScreen(true)
  await load(at, options)
}
const isMusicItem = (one: Item) => isAudio(one)

/** Opens the item at a place in the queue. */
async function load(at: number, options: LoadOptions = {}) {
  const { position: wanted, source: version, audio, subtitle, isPaused: staysPaused = false, keepsFallback = false, awaySince } = options
  clearTimeout(retry)
  const owner = client.value, target = queue.value[at]?.item
  if (!owner || !target) return
  asker = owner
  const mine = ++generation, changes = at !== index.value || openedId !== target.Id || !source.value, isSong = isAudio(target)
  if (changes) engine.pause()
  openedAt = 0
  if (!keepsFallback) { fallback = 0; wasReopened = false; lostAt = null }
  // A group says itself when it goes on.
  if (staysPaused && !sync.isShared.value) isHeld.value = true
  batch(() => {
    index.value = at
    isPreparing.value = true
    error.value = null
    asksStillWatching.value = false
    isBlocked.value = false
    if (changes) {
      hasStarted.value = false; hasPicture.value = false; currentSegment.value = null; showsUpNext.value = false; dismissedUpNext.value = false
      segments.value = []; lyrics.value = null; secondSubtitleIndex.value = null; clearAudioDelay(); subtitleDelay.value = 0
      item.value = target; source.value = null; position.value = 0; loadedTo.value = 0; measured.value = 0
      skipped = new Set()
      brokeOffAt = null
    }
    if (isSong) { showsPlayer.value = false; if (isSmall.value) leaveSmall() } else if (!isSmall.value) showsPlayer.value = true
  })

  // What was looked up ahead of time is for how it's played usually, and for once.
  const ready = version == null && audio == null && subtitle == null && !keepsFallback ? readiness.take(owner, target) : undefined
  readiness.close()
  // A channel that's already open for this is used again. One that opens for nothing has to be closed, or its tuner stays taken.
  const kept = changes ? null : held?.stream ?? null
  let taken: string | null = null
  // Some files can only be sent by the server, though it was told that they play as they are.
  let tries = fallback
  const isShut = (found: MediaSource, audio: number | null) => !!found.SupportsDirectPlay && tries < 1 && isVideo(target) && !isRead(found, audio) && !isOpened(found, audio, abilities())
  const ask = async (options: Omit<Asking, 'stream'>) => {
    const info = await askFor(owner, target, { ...options, stream: taken ?? kept }, tries)
    const stream = info.MediaSources?.find((one) => one.RequiresClosing && one.LiveStreamId)?.LiveStreamId
    if (stream && stream !== kept) taken = stream
    return info
  }
  try {
    // A saved copy needs no connection. Another version or an explicit quality still asks the server.
    const chosen = version ?? (changes ? undefined : source.value?.Id)
    const saved = !tries && bitrateLimit.value == null ? savedFile(owner, target.Id, chosen) : undefined
    const blob = saved?.source ? await fileOf(saved).catch(() => null) : null
    if (mine !== generation) return
    // Lists carry parts of items, so the whole one is fetched in parallel without stalling playback start.
    let full: Item | null | undefined = blob ? saved!.item : ready?.resolvedFull ?? undefined
    const asked = blob ? Promise.resolve(saved!.item) : (ready?.full.then((detail) => detail ?? owner.item(target.Id)).catch(() => null) ?? owner.item(target.Id).catch(() => null)).then((detail) => { full = detail; return detail })
    let from = wanted ?? placeOf(target)
    let info: PlaybackInfo = blob ? { MediaSources: [saved!.source!] } : (!chosen && await ready?.info) || await ask({ version: chosen, from, audio })
    if (info.ErrorCode === 'NoCompatibleStream' && isChannel(target)) {
      // A server that has just started answers this until it has read its tuner's channels.
      await wait(1000)
      info = await ask({ from, audio })
    }
    if (full === undefined) {
      // Give an already-settled promise one microtask turn, otherwise don't block startup.
      await Promise.race([asked, Promise.resolve()])
    }
    if (mine !== generation) return
    if (info.ErrorCode) throw new Error(describe(info.ErrorCode))
    let found = info.MediaSources?.find((one) => one.Id === chosen) ?? info.MediaSources?.[0]
    if (!found) throw new Error('This item has no playable file.')

    const detail = full ?? null
    if (wanted == null) from = blob && detail && (detail.UserData?.LastPlayedDate ?? '') >= (target.UserData?.LastPlayedDate ?? '') ? placeOf(detail, detail) : placeOf(target, detail)
    const { tracks, burns } = tracksOf(found, detail, audio, subtitle)
    const seeksBefore = seeks, pickedBefore = picked, askedAt = Date.now(), hadWanted = wanted != null
    // Songs don't say which sound is theirs, as there's only one.
    let isOther = (audio == null && tracks.audio != null && tracks.audio !== (found.DefaultAudioStreamIndex ?? audioOf(found)[0]?.Index) && !isRead(found, tracks.audio)) || burns
    for (let asks = 0; asks < 2 && !blob; asks++) {
      if (isShut(found, tracks.audio)) tries = 1; else if (!isOther) break
      isOther = false
      info = await ask({ version: found.Id, from, audio: tracks.audio ?? undefined, burns: burns ? tracks.subtitle! : undefined })
      if (mine !== generation) return
      if (info.ErrorCode) throw new Error(describe(info.ErrorCode))
      found = info.MediaSources?.find((one) => one.Id === found!.Id) ?? info.MediaSources?.[0] ?? found
    }
    const local = blob ? { file: URL.createObjectURL(blob), subtitles: Object.fromEntries(Object.entries(saved?.subtitles ?? {}).map(([index, data]) => [index, URL.createObjectURL(data)])) } : null
    const { url, how } = local ? { url: local.file, how: 'DirectPlay' as const } : streamOf(owner, target, found, info.PlaySessionId, tries)

    batch(() => {
      releaseFile()
      localMedia.value = local
      if (full) item.value = full
      source.value = found!
      method.value = how
      audioIndex.value = tracks.audio
      subtitleIndex.value = tracks.subtitle
      minute.value = Date.now()
    })
    burnt = burns && !local
    // If full details arrive after playback opens, update item metadata, reconcile saved tracks, and adjust resume position unless the user has sought.
    if (detail == null) {
      asked.then((late) => {
        if (!late || mine !== generation) return
        item.value = late
        let movedTo: number | null = null
        if (!hadWanted && !isChannel(target) && seeks === seeksBefore && Date.now() - askedAt < 5000 && hasMoved(target, late)) {
          const place = placeOf(target, late)
          if (Math.abs(place - now()) > 1) movedTo = place
        }
        const active = source.value
        if (active && picked === pickedBefore && (audio == null || subtitle == null)) {
          const resolved = tracksOf(active, late, audio, subtitle)
          const audioChanged = audio == null && resolved.tracks.audio != null && resolved.tracks.audio !== audioIndex.value
          const subChanged = subtitle == null && (resolved.tracks.subtitle !== subtitleIndex.value || resolved.burns !== burnt)
          if (audioChanged) {
            audioIndex.value = resolved.tracks.audio
            if (subtitle == null) subtitleIndex.value = resolved.tracks.subtitle
            reload(undefined, movedTo ?? undefined)
            return
          }
          if (subChanged) {
            subtitleIndex.value = resolved.tracks.subtitle
            if (resolved.burns || burnt) {
              reload(undefined, movedTo ?? undefined)
              return
            }
            report()
          }
        }
        if (movedTo != null) applySeek(movedTo)
      })
    }
    session = info.PlaySessionId ?? null
    opener = owner
    const before = held
    held = { owner, session, stream: found.RequiresClosing ? found.LiveStreamId ?? null : null, encodes: how !== 'DirectPlay' }
    if (before) release({ ...before, stream: before.stream === held.stream ? null : before.stream })
    taken = null
    opensPaused = staysPaused || isHeld.value
    // Opened again while it's paused, after a computer woke up for one, it's still something that was watched long ago.
    isForgotten = !changes && opensPaused && hasPlace() && (isForgotten || (hasReported && isStale()))
    hasReported = false
    lastPosition = from
    openedId = target.Id
    openedAt = Date.now()
    isRecovering = false
    position.value = from
    goesOnAt = isGrowing.value && from > 0 ? from : null
    applySound()
    const way = isRead(found, tracks.audio, tries) ? filmOf(url, found, tracks.audio, from) : null
    if (!!way !== engine.isFilm) clearAudioDelay()
    const film = way ? (audioDelay.value ? new Film({ ...way, delay: audioDelay.value }) : ready?.film(way) ?? new Film(way)) : undefined
    await engine.open({ url: film ? relayOf(owner, target, found, info.PlaySessionId, tracks.audio) : url, isStream: how !== 'DirectPlay', start: from, isPaused: opensPaused, isLive: isLive.value, film }, isSong)
    if (mine !== generation) return
    if (isHeld.value) { opensPaused = true; engine.pause() }
    applyRate()
    startBeating()
    if (local && saved?.segments?.length) segments.value = saved.segments
    else loadExtras(owner, target, mine)
  } catch (problem) {
    if (mine !== generation) return
    const shared = sync.isShared.value
    fail((problem as Error).message, awaySince != null)
    // Nobody looks at the screen while music plays, so it goes on by itself once the server is back. Hours later that would only be a fright.
    if (!isSong || isHeld.value || shared || !(problem instanceof ServerError) || problem.kind !== 'unreachable') return
    const since = awaySince ?? Date.now()
    retry = window.setTimeout(() => { if (mine === generation && Date.now() - since < 300_000) load(index.value, { ...options, keepsFallback: true, awaySince: since }) }, patience.seconds * 1000)
  } finally { ready?.drop(); if (taken) release({ owner, session: null, stream: taken, encodes: false }) }
}
/** Where it goes on, which the server may know better than the list that it was chosen from. */
function placeOf(target: Item, full?: Item | null): number {
  if (isChannel(target)) return 0
  const from = Math.max(0, resumePosition(full && hasMoved(target, full) ? full : target) - settings.value.resumeRewind), length = runtime(full ?? target)
  // Something that's nearly over starts again.
  return full !== undefined && length && from > length - 15 ? 0 : from
}
/** Which sound and subtitles it has, and whether the server has to draw those into the picture. */
function tracksOf(found: MediaSource, full: Item | null, audio?: number, subtitle?: number) {
  // Asked how to play a file, the server names the first sound the browser can play, whatever its language. The item itself has the right one.
  const itself = full?.MediaSources?.find((one) => one.Id === found.Id) ?? found
  const tracks = chooseTracks(found, itself, audio, subtitle)
  const drawn = subtitlesOf(found).find((one) => one.Index === tracks.subtitle), mustBurn = !!drawn && !isDrawn(found, drawn)
  // A subtitle that's only on because the file says so isn't worth making the server draw it into every picture.
  if (mustBurn && subtitle == null && !picked?.subtitle && !settings.value.burnInSubtitles && !isWanted(drawn, full)) tracks.subtitle = null
  return { tracks, burns: mustBurn && tracks.subtitle != null }
}
/** Whether the subtitles are part of the picture. */
let burnt = false
/** Whether someone asked for these subtitles, for this title before or for all of them. */
function isWanted(stream: MediaStream, full: Item | null) {
  const { SubtitleMode, RememberSubtitleSelections } = playback.configuration() ?? {}, seen = full?.UserData
  return stream.IsForced || SubtitleMode === 'Always' || (RememberSubtitleSelections !== false && !!(seen?.PlaybackPositionTicks || seen?.LastPlayedDate))
}
/** Those that turned out to be more than this browser can draw. */
const undrawable = new Set<string>()
const isDrawn = (from: MediaSource, stream: MediaStream) => canDraw(stream, from) && !settings.value.burnInSubtitles && !undrawable.has(trackKey(from, stream))
/** Files beside the film are known by their names. Their numbers change whenever another one is added. */
export const trackKey = (from: MediaSource, stream: MediaStream) => `${client.peek()?.accountKey}/${from.Id}/${stream.IsExternal && stream.Path ? stream.Path : stream.Index}`

interface Asking { version?: string; from: number; audio?: number; /** Which subtitles the server has to draw into the picture. It only hears about those. */ burns?: number; stream: string | null; /** Nobody is playing it yet. Then the server may not start anything for it, such as one of its tuners, because nothing would ever stop it. */ isEarly?: boolean }
const limitFor = (target: Item) => { const { musicBitrate, homeBitrate, awayBitrate } = settings.value; return bitrateLimit.value ?? (isAudio(target) ? musicBitrate : isAtHome ? homeBitrate : awayBitrate) }
async function askFor(owner: Client, target: Item, { version, from, audio, burns, stream: open, isEarly }: Asking, tries = fallback): Promise<PlaybackInfo> {
  const { audioChannels } = settings.value, limit = limitFor(target), isBurning = burns != null
  const ask = (MediaSourceId?: string) => owner.playbackInfo(target.Id, {
    UserId: owner.userId, MaxStreamingBitrate: limit || 1_000_000_000, StartTimeTicks: Math.round(from * TICKS), AudioStreamIndex: audio, SubtitleStreamIndex: burns ?? -1, MediaSourceId,
    MaxAudioChannels: audioChannels || undefined, DeviceProfile: deviceProfile(abilities(), limit, settings.value, isBurning, owner.legacy),
    EnableDirectPlay: tries < 1 && !isBurning, EnableDirectStream: tries < 2, EnableTranscoding: true, AllowVideoStreamCopy: tries < 2, AllowAudioStreamCopy: tries < 2, AutoOpenLiveStream: !isEarly, LiveStreamId: open ?? undefined,
    AlwaysBurnInSubtitleWhenTranscoding: isBurning || undefined,
  })
  const info = await ask(version), found = info.MediaSources?.[0]
  // The server only listens to which subtitles are wanted when it's told which file they're in. Until then it draws in those that the file has on.
  return !version && !isBurning && found?.Id && !found.RequiresClosing && /[?&]SubtitleMethod=Encode/i.test(found.TranscodingUrl ?? '') ? ask(found.Id) : info
}

function streamOf(owner: Client, target: Item, found: MediaSource, id?: string, tries = fallback): { url: string; how: Method } {
  if (found.SupportsDirectPlay && tries < 1) {
    const ending = found.Container?.split(',')[0]
    return { url: owner.mediaUrl(`/${isAudio(target) ? 'Audio' : 'Videos'}/${target.Id}/stream${ending ? `.${ending}` : ''}`, { static: true, mediaSourceId: found.Id, tag: found.ETag, playSessionId: id, liveStreamId: found.LiveStreamId, deviceId: owner.deviceId }), how: 'DirectPlay' }
  }
  if (!found.TranscodingUrl) throw new Error("The server can't stream this file.")
  let url = owner.playbackUrl(found.TranscodingUrl)
  // For live channels the server forgets that a copy of the video was no use.
  if (tries > 1 && !/AllowVideoStreamCopy/i.test(url)) url += '&AllowVideoStreamCopy=false'
  return { url, how: copiesVideo(url) && tries < 2 ? 'DirectStream' : 'Transcode' }
}

/** Whether it's a file that Bloom takes apart itself. */
const isRead = (found: MediaSource, audio: number | null, tries = fallback) => !!found.SupportsDirectPlay && tries < 1 && isReadHere(found, audio, abilities())
function filmOf(url: string, found: MediaSource, audio: number | null, start: number): Way {
  // The file only knows its tracks by their order, and subtitles beside it aren't in there.
  const sound = audio == null ? null : audio - (found.MediaStreams ?? []).filter((one) => one.IsExternal && (one.Index ?? 0) < audio).length
  return { url, sound, start, most: settings.value.audioChannels || 8, layout: audioOf(found).find((one) => one.Index === audio)?.ChannelLayout }
}
/** The same film as the server would send it, for a television that Safari plays it on. */
function relayOf(owner: Client, target: Item, found: MediaSource, id: string | undefined, audio: number | null) {
  return owner.mediaUrl(`/Videos/${target.Id}/master.m3u8`, { deviceId: owner.deviceId, mediaSourceId: found.Id, videoCodec: 'hevc,h264', audioCodec: 'aac,ac3,eac3', audioStreamIndex: audio ?? undefined, playSessionId: id, segmentContainer: 'mp4', minSegments: 1, tag: found.ETag, transcodeReasons: 'ContainerNotSupported' })
}

// MARK: Ahead of time

const readiness = new Readiness({
  key: () => { const { cinemaMode, audioChannels, burnInSubtitles, hdr, maxHeight, resumeRewind } = settings.peek(); return JSON.stringify([limitFor({ Id: '' }), cinemaMode, audioChannels, burnInSubtitles, hdr, maxHeight, resumeRewind]) },
  ask: (owner, target) => {
    const from = placeOf(target)
    return {
      owner, queue: build(owner, target).catch(() => null), intros: settings.peek().cinemaMode && target.Type === 'Movie' && resumePosition(target) === 0 ? owner.intros(target.Id).catch(() => []) : null, full: owner.item(target.Id).catch(() => null),
      info: askFor(owner, target, { from, stream: null, isEarly: true }, 0).then((info) => (info.ErrorCode || !info.MediaSources?.length || info.MediaSources[0].RequiresOpening ? null : info), () => null),
    }
  },
  way: (owner, target, full, info) => {
    const found = info.MediaSources![0], { tracks, burns } = tracksOf(found, full)
    return isRead(found, tracks.audio, 0) && !burns ? filmOf(streamOf(owner, target, found, info.PlaySessionId, 0).url, found, tracks.audio, placeOf(target, full)) : null
  },
  // Someone who's out may pay for what's read.
  open: (way) => new Film(way, isAtHome ? { seconds: 12, bytes: 30_000_000 } : { seconds: 6, bytes: 10_000_000 }),
})
/** Gets something ready that will probably be played next. With `opens` its first seconds are read as well. Nothing is said to the server about it.
 *  `afterThis` is for what comes after what's playing now. */
function getReady(target: Item, opens: boolean, afterThis = false): Promise<void> | undefined {
  const owner = client.peek()
  if (!owner || (!afterThis && (isActive.peek() || isPreparing.peek())) || sync.isActive.peek() || (!isVideo(target) && !isAudio(target)) || isChannel(target) || isProgram(target) || isMissing(target)) return
  if (savedFile(owner, target.Id)) return
  return readiness.prepare(owner, target, opens)
}

/** Whether the picture stays as it is, and only what's around it or the sound is made anew. The server writes its reasons into the address. */
export function copiesVideo(url: string) {
  const reasons = new URLSearchParams(url.split('?')[1]).get('TranscodeReasons')?.split(',') ?? []
  return !reasons.some((one) => one !== 'VideoCodecTagNotSupported' && /Video|Bitrate(?!NotSupported)|Subtitle|RefFrames|DirectPlayError/.test(one))
}

const describe = (code: string) => ({
  NotAllowed: "You don't have permission to play this.", NoCompatibleStream: 'The server has no version of this that can be played.', RateLimitExceeded: 'The server is streaming to as many devices as it allows.',
} as Record<string, string>)[code] ?? "The server can't play this."

/** Whether the server knows of a newer place than the list that was played from, because it was watched elsewhere since. */
function hasMoved(listed: Item, full: Item) {
  if (!listed.UserData) return true
  // What was only just closed here may not have reached the server yet.
  if (lastStopped?.id === listed.Id && Date.now() - lastStopped.at < 15_000) return false
  return (full.UserData?.LastPlayedDate ?? '') > (listed.UserData.LastPlayedDate ?? '')
}

async function loadExtras(owner: Client, target: Item, mine: number) {
  if (isVideo(target)) { const found = await owner.segments(target.Id); if (mine === generation) segments.value = found }
  if (isAudio(target)) { const found = await owner.lyrics(target.Id).catch(() => null); if (mine === generation) lyrics.value = found }
}

// MARK: Tracks

function chooseTracks(found: MediaSource, itself: MediaSource, audio?: number, subtitle?: number) {
  const sounds = audioOf(found), texts = subtitlesOf(found), known = (at?: number) => (at != null && at >= 0 ? at : null)
  return {
    audio: audio ?? match(picked?.audio, sounds) ?? known(itself.DefaultAudioStreamIndex) ?? sounds[0]?.Index ?? null,
    subtitle: subtitle != null ? known(subtitle) : picked?.noSubtitles ? null : match(picked?.subtitle, texts) ?? known(itself.DefaultSubtitleStreamIndex),
  }
}

/** Finds the closest track in another episode: same language and title, then same language. */
export function match(wanted: MediaStream | undefined, streams: MediaStream[]): number | null {
  if (!wanted) return null
  const same = streams.filter((one) => one.Language === wanted.Language), kind = same.filter((one) => !!one.IsForced === !!wanted.IsForced && !!one.IsHearingImpaired === !!wanted.IsHearingImpaired)
  return (kind.find((one) => one.Title === wanted.Title && one.Codec === wanted.Codec) ?? kind.find((one) => one.Title === wanted.Title) ?? kind[0] ?? same[0])?.Index ?? null
}

function selectAudio(at: number) {
  if (at === audioIndex.value || !source.value) return
  audioIndex.value = at
  picked = { ...picked, audio: audioOf(source.value).find((one) => one.Index === at) }
  reload()
}

function selectSubtitle(at: number | null, needsNew = false) {
  if (at === subtitleIndex.value || !source.value) return
  const chosen = subtitlesOf(source.value).find((one) => one.Index === at)
  subtitleIndex.value = at
  if (secondSubtitleIndex.value === at) secondSubtitleIndex.value = null
  picked = { ...picked, subtitle: chosen, noSubtitles: at == null }
  // Those that are part of the picture need a new one, to come and to go.
  if (needsNew || burnt || (chosen && !isDrawn(source.value, chosen))) reload(); else report()
}

/** Has the server draw the subtitles into the video, because they couldn't be drawn here. */
function burnSubtitle() {
  const shown = source.value && subtitlesOf(source.value).find((one) => one.Index === subtitleIndex.value)
  if (!shown || burnt) return
  undrawable.add(trackKey(source.value!, shown))
  picked = { ...picked, subtitle: shown }
  reload()
}

/** Reads the item's streams again after subtitles were added on the server. Says whether there was a new one to show. */
async function refreshStreams(): Promise<boolean> {
  const id = entry.value?.item.Id, old = source.value, owner = client.value
  if (!id || !old || !owner) return false
  const known = new Set(subtitlesOf(old).map((one) => one.Path))
  const fresh = (await owner.item(id).catch(() => null))?.MediaSources?.find((one) => one.Id === old.Id)
  if (!fresh || client.value !== owner || entry.value?.item.Id !== id || source.value?.Id !== old.Id) return false
  const now = source.value!, moved = (at: number | null) => movedTo(at, now.MediaStreams ?? [], fresh.MediaStreams ?? []), audio = moved(audioIndex.value)
  // The server goes by the numbers too, so what it's making has to be asked for by the new ones.
  const needsNew = audio !== audioIndex.value && method.value !== 'DirectPlay'
  batch(() => {
    source.value = { ...now, MediaStreams: fresh.MediaStreams }
    audioIndex.value = audio
    subtitleIndex.value = moved(subtitleIndex.value)
    secondSubtitleIndex.value = moved(secondSubtitleIndex.value)
  })
  const added = subtitlesOf(fresh).find((one) => one.IsExternal && !known.has(one.Path))
  if (!added) { if (needsNew) reload(); return false }
  selectSubtitle(added.Index, needsNew)
  return true
}
/** The number that a stream has after the file was read anew. */
export function movedTo(at: number | null, old: MediaStream[], fresh: MediaStream[]): number | null {
  const was = old.find((one) => one.Index === at)
  if (!was) return null
  const alike = (one: MediaStream) => one.Type === was.Type && !!one.IsExternal === !!was.IsExternal && (!was.IsExternal || one.Path === was.Path)
  return fresh.filter(alike)[old.filter(alike).indexOf(was)]?.Index ?? null
}

// MARK: Sound

let graph: { context: AudioContext; delay: DelayNode } | null = null
function applySound() {
  const { volume, muted, normalization } = settings.value, playing = entry.value?.item
  const gain = !playing || normalization === 'off' ? 0 : (normalization === 'album' ? playing.AlbumNormalizationGain : undefined) ?? playing.NormalizationGain ?? 0
  for (const element of [engine.video, engine.audio]) {
    // Ears don't hear evenly, so half way sounds half as loud this way.
    element.volume = loudness(volume, gain)
    element.muted = muted
  }
}
/** What's quieter than the rest goes up as far as there's room. */
export const loudness = (volume: number, gain: number) => Math.min(1, Math.max(0, (volume / 100) ** 3 * 10 ** (Math.min(12, gain) / 20)))
function clearAudioDelay() {
  audioDelay.value = 0
  if (graph) graph.delay.delayTime.value = 0
}
// In a file we can shift timestamps either way. Streams played by the browser can only be delayed by its mixer.
export const canDelayAudio = () => engine.isFilm || (!abilities().playsHls && typeof AudioContext !== 'undefined')
function setAudioDelay(seconds: number) {
  audioDelay.value = Math.max(engine.isFilm ? -5 : 0, Math.min(5, Math.round(seconds * 20) / 20))
  if (engine.currentFilm) return engine.currentFilm.setAudioDelay(audioDelay.value)
  if (!graph && audioDelay.value > 0) {
    const context = new AudioContext(), delay = context.createDelay(5)
    context.createMediaElementSource(engine.video).connect(delay).connect(context.destination)
    graph = { context, delay }
  }
  if (graph) { graph.delay.delayTime.value = audioDelay.value; graph.context.resume() }
}

function setVolume(value: number) {
  const volume = Math.min(100, Math.max(0, value))
  change({ volume, muted: volume > 0 ? false : settings.value.muted })
  applySound()
  reportSoon()
}
function setMuted(muted: boolean) { change({ muted }); applySound(); reportSoon() }
let soon = 0
/** Someone with a remote control sees the new volume right away. A drag along the line counts once. */
function reportSoon() { clearTimeout(soon); soon = window.setTimeout(report, 400) }

function applyRate() {
  engine.element.defaultPlaybackRate = pace.value
  engine.element.playbackRate = pace.value
}
function setSpeed(value: number) {
  speed.value = Math.min(4, Math.max(0.25, Math.round(value * 100) / 100))
  if (settings.value.rememberSpeed) change({ speed: speed.value })
}
/** While a finger is held on the picture. */
function rush(rate: number | null) { engine.element.playbackRate = rate ?? pace.value }

// MARK: Controls

const offersPlay = computed(() => isPaused.value && !sync.isStarting.value)
function toggle() { if (offersPlay.value || asksStillWatching.value) resume(); else pause() }
function pause() { if (sync.isShared.value) sync.requestPause(); else hold() }
function hold() {
  clearTimeout(retry)
  isHeld.value = isPreparing.value
  engine.pause()
}
function resume() {
  const wasBlocked = isBlocked.value
  engine.unlock()
  isBlocked.value = false
  if (asksStillWatching.value) return keepWatching()
  autoplayed = 0
  if (sync.isShared.value) {
    // The group's answer comes too late for a browser that only starts something in the touch itself.
    if (wasBlocked) engine.play()
    return sync.requestPlay()
  }
  applyPlay()
}
function applyPlay() {
  isHeld.value = opensPaused = false
  if (error.value != null) return reload()
  // Until something new is open, that's still what was on before. It begins by itself.
  if (openedId !== item.value?.Id) return
  if (engine.isEnded) { load(index.value, { position: 0 }); return }
  engine.play()
}

function seek(time: number, slack = 0) {
  // Until it's open nobody knows where it goes on from, and a step from the start would be kept as the new place.
  if (isLive.value || openedId !== item.value?.Id) return
  const target = Math.min(Math.max(0, time), Math.max(0, duration.value > 0 ? duration.value - 0.5 : Infinity))
  if (sync.isShared.value) return sync.requestSeek(target)
  const landing = engine.currentFilm?.landing
  applySeek(slack && landing ? landing.near(target, duration.value, slack) : target)
}
function applySeek(target: number, isSkip = false) {
  if (!isSkip) engine.currentFilm?.landing?.reset()
  seeks += 1
  goesOnAt = null
  lastPosition = target
  position.value = target
  // Whoever chooses a place is here again, and wants that one.
  if (isForgotten) reportStart()
  // Going back to before a segment should offer or skip it again.
  for (const one of segments.value) if (start(one) > target) skipped.delete(one.Id ?? '')
  engine.seek(target)
}
function skip(seconds: number) {
  const film = engine.currentFilm
  if (sync.isShared.value) return seek((sync.pendingSeek() ?? now()) + seconds)
  if (!film?.landing || !film.duration || isLive.value || openedId !== item.value?.Id) return seek(now() + seconds)
  const { place, next } = film.landing.skip(now(), seconds, film.duration, performance.now())
  applySeek(place, true)
  film.expect(next)
}
/** One picture forward or back, and stays there. */
function step(direction: 1 | -1) {
  if (isLive.value || !isFilm.value || sync.isShared.value) return
  if (!isPaused.value) pause()
  const picture = videoOf(source.value ?? undefined)
  applySeek(Math.min(duration.value, Math.max(0, now() + direction / (picture?.RealFrameRate || picture?.AverageFrameRate || 24))))
}

function goNext() {
  if (sync.isShared.value) return sync.requestNext()
  if (next.value) advance(index.value + 1); else if (repeat.value === 'RepeatAll') advance(0)
}
/** Goes back to the start first, and to the one before when it's already near that. */
function previous() {
  if (sync.isShared.value) return sync.requestPrevious()
  if ((now() > 5 && !isLive.value) || index.value === 0) seek(0); else advance(index.value - 1)
}
/** The button always goes to the one before. Keys and headphones go to the start first. */
function goPrevious() { if (sync.isShared.value) sync.requestPrevious(); else if (index.value > 0) { engine.unlock(); advance(index.value - 1) } else seek(0) }
function jump(key: number) {
  const at = queue.value.findIndex((one) => one.key === key)
  if (at < 0) return
  engine.unlock()
  if (sync.isShared.value) sync.requestItem(at); else advance(at)
}

function advance(to: number, isAutomatic = false) {
  const target = queue.value[to]
  if (!target) return
  if (!isAutomatic) autoplayed = 0
  isHeld.value = false
  reportStop()
  load(to, { position: isAutomatic || isAudio(target.item) ? 0 : undefined })
}

function nextChapter() {
  const found = chapters.value.find((one) => (one.StartPositionTicks ?? 0) / TICKS > now() + 0.5)
  if (found) seek((found.StartPositionTicks ?? 0) / TICKS); else goNext()
}
function previousChapter() {
  const found = chapters.value.findLast((one) => (one.StartPositionTicks ?? 0) / TICKS < now() - 3)
  seek(found ? (found.StartPositionTicks ?? 0) / TICKS : 0)
}

function skipSegment() { if (currentSegment.value) leaveSegment(currentSegment.value) }
function leaveSegment(segment: Segment) {
  skipped.add(segment.Id ?? '')
  if (isLastPart(segment)) return goNext()
  seek(end(segment))
}
const isLastPart = (segment: Segment) => segment.Type === 'Outro' && end(segment) >= duration.value - 5 && !!next.value

function setRepeat(mode: Repeat) { if (sync.isShared.value) return sync.requestRepeat(mode); repeat.value = mode; report() }
/** What the group repeats, and whether its list is shuffled. */
function applyOrder(mode: string | undefined, isOn: boolean) {
  if (mode === 'RepeatNone' || mode === 'RepeatAll' || mode === 'RepeatOne') repeat.value = mode
  isShuffled.value = isOn
}
const cycleRepeat = () => setRepeat(repeat.value === 'RepeatNone' ? 'RepeatAll' : repeat.value === 'RepeatAll' ? 'RepeatOne' : 'RepeatNone')

function toggleShuffle() {
  const current = entry.value
  if (!current) return
  if (sync.isShared.value) return sync.requestShuffle(!isShuffled.value)
  batch(() => {
    isShuffled.value = !isShuffled.value
    if (isShuffled.value) {
      original = queue.value
      queue.value = [current, ...shuffle(queue.value.filter((one) => one !== current))]
      index.value = 0
    } else {
      const present = new Set(queue.value), known = new Set(original)
      queue.value = [...original.filter((one) => present.has(one)), ...queue.value.filter((one) => !known.has(one))]
      index.value = Math.max(0, queue.value.indexOf(current))
    }
  })
}

function setBitrate(limit: number | null) { bitrateLimit.value = limit; reload() }

/** Opens the stream again at the same place, after a change that needs a new one. */
function reload(version?: string, at?: number) {
  if (!isActive.value) return
  if (error.value && sync.canRejoin.value && !version && at == null) return void sync.rejoin()
  // Until something new has opened, the player still has the place of what was on before.
  const place = at ?? (openedId !== item.value?.Id ? undefined : error.value == null && now() > 0 ? now() : lastPosition)
  const keeps = !version || version === source.value?.Id, wasPaused = isPaused.value && error.value == null && hasStarted.value
  // What went wrong with a channel may be the channel, so it's opened anew.
  if (error.value != null) letGo(); else stopEncoding()
  load(index.value, { position: isLive.value ? undefined : place, source: version ?? source.value?.Id, audio: keeps ? audioIndex.value ?? undefined : undefined, subtitle: keeps ? subtitleIndex.value ?? -1 : undefined, isPaused: wasPaused, keepsFallback: true })
}

function stop() {
  sync.stepAway()
  generation++
  lists++
  reportStop()
  clearInterval(beat)
  if (isSmall.value) leaveSmall()
  engine.close()
  releaseFile()
  openedId = null
  session = null
  original = []
  picked = null
  clearTimeout(sleepClock)
  batch(() => {
    queue.value = []; index.value = 0; item.value = null; source.value = null; segments.value = []; lyrics.value = null; currentSegment.value = null; showsUpNext.value = false
    hasStarted.value = false; hasPicture.value = false; isPreparing.value = false; isHeld.value = false; isWaiting.value = false; isPaused.value = true; error.value = null; asksStillWatching.value = false
    showsPlayer.value = false; bitrateLimit.value = null; fit.value = 'fit'; sleepTimer.value = null; repeat.value = 'RepeatNone'; position.value = 0; loadedTo.value = 0
    if (!settings.value.rememberSpeed) speed.value = 1
  })
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {})
}

/** Someone else is in front now. */
function leave() {
  // What was still being looked up for the last person isn't for the next one.
  if (isActive.value || showsPlayer.value) stop(); else generation++
  readiness.forget()
  sync.reset()
  locate()
  return told
}
/** The same person signed in anew, which ended the sign-in that everything here was asked for with. The address of what's playing has it in it too, so that's opened again. */
function renew() {
  const owner = client.value
  if (!owner || (asker?.token === owner.token && asker?.base === owner.base)) return
  asker = opener = owner
  if (held) held.owner = owner
  // What's over, or didn't work, only begins again when someone wants it to.
  if (!localMedia.peek() && error.value == null && !asksStillWatching.value && !engine.isEnded) reload()
}
/** Finds out whether this browser is on the server's own network. A phone is carried in and out of it. */
function locate() { client.value?.isAtHome().then((isIt) => { isAtHome = isIt }, () => {}) }

// MARK: The queue

const spliced = <T>(list: T[], at: number, count: number, ...added: T[]) => { const all = [...list]; all.splice(at, count, ...added); return all }

function playNext(items: Item[]) {
  if (!items.length) return
  if (!isActive.value) { playList(items); return }
  message.value = items.length === 1 ? 'Playing next' : `${items.length} items playing next`
  if (sync.isShared.value) return sync.requestMore(items.map((one) => one.Id), true)
  const added = items.map((one) => entryOf(one)), current = entry.value!, place = original.indexOf(current)
  queue.value = spliced(queue.value, index.value + 1, 0, ...added)
  original = spliced(original, place + 1, 0, ...added)
}
function addToQueue(items: Item[]) {
  if (!items.length) return
  if (!isActive.value) { playList(items); return }
  message.value = items.length === 1 ? 'Added to queue' : `${items.length} items added to queue`
  if (sync.isShared.value) return sync.requestMore(items.map((one) => one.Id), false)
  const added = items.map((one) => entryOf(one))
  queue.value = [...queue.value, ...added]
  original = [...original, ...added]
}
function remove(key: number) {
  const at = queue.value.findIndex((one) => one.key === key)
  if (at < 0 || at === index.value) return
  if (sync.isShared.value) return sync.requestRemoval([at])
  batch(() => { queue.value = spliced(queue.value, at, 1); if (at < index.value) index.value-- })
  original = original.filter((one) => one.key !== key)
}
/** Moves an entry to the place that another has now. */
function move(from: number, to: number) {
  if (sync.isShared.value) return sync.requestMove(from, to)
  const current = entry.value, list = [...queue.value], [moved] = list.splice(from, 1)
  if (!moved) return
  list.splice(to, 0, moved)
  batch(() => { queue.value = list; index.value = Math.max(0, list.indexOf(current!)) })
}
function clearUpcoming() {
  lists++
  if (sync.isShared.value) return sync.requestRemoval(queue.value.map((_, at) => at).slice(index.value + 1))
  const kept = queue.value.slice(0, index.value + 1), gone = new Set(queue.value.slice(index.value + 1))
  queue.value = kept
  original = original.filter((one) => !gone.has(one))
}
/** Changes what comes before and after without touching what's playing. */
function updateQueue(items: Item[], at: number) {
  const current = entry.value, keeps = !!current && current.item.Id === items[at]?.Id, before = new Map<string, QueueEntry[]>()
  for (const one of queue.value) if (!keeps || one !== current) before.set(one.item.Id, [...before.get(one.item.Id) ?? [], one])
  // What was there before stays the same entry, so that the list on the screen moves and isn't made anew.
  const entryFor = (item: Item) => before.get(item.Id)?.shift() ?? entryOf(item)
  batch(() => { queue.value = items.map((one, i) => (i === at && keeps ? current : entryFor(one))); index.value = at })
  original = queue.value
}
/** Puts the rest of a list around the part that was played from, whatever has been done to the queue since. */
function widen(part: Item[], all: Item[]) {
  const first = all.findIndex((one) => one.Id === part[0].Id), last = all.findIndex((one) => one.Id === part[part.length - 1].Id)
  if (first < 0 || last < first) return
  const before = all.slice(0, first).map((one) => entryOf(one)), after = all.slice(last + 1).map((one) => entryOf(one))
  batch(() => {
    if (isShuffled.value) queue.value = [...queue.value.slice(0, index.value + 1), ...shuffle([...queue.value.slice(index.value + 1), ...before, ...after])]
    else { queue.value = [...before, ...queue.value, ...after]; index.value += before.length }
  })
  original = [...before, ...original, ...after]
}
/** Takes over a queue from the others who are watching. */
async function replaceQueue(items: Item[], at: number, place: number, staysPaused: boolean) {
  lists++
  const isSame = entry.value?.item.Id === items[at]?.Id && engine.isOpen && !error.value
  // What was on says where it stopped while it's still the current one.
  if (!isSame) reportStop()
  updateQueue(items, at)
  if (!isSame) return load(at, { position: place, isPaused: staysPaused })
  if (staysPaused) engine.pause()
  if (Math.abs(now() - place) > 0.3) applySeek(place)
}

function setSleepTimer(timer: SleepTimer) {
  clearTimeout(sleepClock)
  sleepTimer.value = timer
  if (timer && timer !== 'end') sleepClock = window.setTimeout(() => { sleepTimer.value = null; hold() }, Math.max(0, timer.at - Date.now()))
}

// MARK: Moving on

function noteStarted() {
  if (!hasStarted.value && !isPreparing.value && (isMusic.value ? (now() > 0 || !engine.isPaused) : hasPicture.value)) hasStarted.value = true
}

engine.on.ready = () => {
  hasPicture.value = true
  if (engine.isPaused) {
    isPreparing.value = false
    // Nothing begins to play here, and the server still has to know what's open and where.
    if (opensPaused && !isForgotten) reportStart()
  }
  noteStarted()
}
engine.on.playing = () => {
  isPaused.value = engine.isPaused
  if (engine.isPaused || engine.isWaiting) return
  isPreparing.value = false
  isBlocked.value = false
  isHeld.value = false
  noteStarted()
  if (!hasReported) reportStart(); else report()
}
engine.on.paused = () => { isPaused.value = true; if (!engine.isEnded && hasReported) report() }
engine.on.moved = () => { tick(); report() }
engine.on.waiting = () => { isWaiting.value = engine.isWaiting }
engine.on.blocked = () => { isPreparing.value = false; isBlocked.value = true; isPaused.value = true }
engine.on.failed = (reason, isGone) => recover(reason, isGone)
engine.on.ended = () => { if (!isPreparing.value && !error.value) finished() }
engine.on.small = (isOn) => {
  if (isSmall.value === isOn) return
  isSmall.value = isOn
  if (isActive.value && isFilm.value) showsPlayer.value = !isOn
}

/** Asks for the same thing again, just as it was. */
const reopen = (place: number, staysPaused = isPaused.value && (hasStarted.value || opensPaused)) => { letGo(); return load(index.value, { isPaused: staysPaused, position: isLive.value ? undefined : place, source: source.value?.Id, audio: audioIndex.value ?? undefined, subtitle: subtitleIndex.value ?? -1, keepsFallback: true }) }

/** Asks the server for something easier, and then for the easiest there is, before giving up. */
function recover(reason: string, isGone = false) {
  // What was on before can still complain while the next one is asked for.
  if (isRecovering || !isActive.value || openedId !== item.value?.Id) return
  isRecovering = true
  console.warn('Bloom: playback failed', reason, fallback)
  askAgain()
  const place = Math.max(lastPosition, now())
  // A server that was away for a while has nothing wrong with what it sent before. If it's still away, that's what the message says, and trying again goes on as it was.
  if (isGone && (lostAt == null || place > lostAt + 5)) { lostAt = place; return void reopen(place) }
  if (fallback >= 2 || (isMusic.value && fallback >= 1)) return fail(isMusic.value ? "This song can't be played." : "This video can't be played.")
  // What already came through the server's hands is made anew at once.
  fallback = method.value === 'DirectPlay' ? 1 : 2
  reopen(place)
}

/** Whether it stopped well before the end. Lengths are often a little off, so the last stretch counts as the end. */
export const brokeOff = (at: number, length: number) => length > 0 && at < length * 0.9 && length - at > 20

function finished() {
  const current = entry.value
  if (!current) return
  if (isLive.value) return fail('This channel stopped.')
  const reached = lastPosition
  if (brokeOff(reached, duration.value)) {
    // The browser gives up on a server that stays away and calls it the end. It mustn't count as watched.
    if (brokeOffAt == null || reached >= brokeOffAt + 30) {
      brokeOffAt = reached
      // The browser stops at what it takes for the end, but nobody paused it.
      reopen(Math.max(0, reached - 2), false)
      return
    }
    // Songs with a wrong length are common, and the next one can play.
    if (!isMusic.value) return fail("The rest of this video can't be read.")
  }
  if (repeat.value === 'RepeatOne' && !sync.isShared.value) { load(index.value, { position: 0 }); return }
  lastPosition = duration.value
  if (sleepTimer.value === 'end') { setSleepTimer(null); return closeAfterEnd() }
  if (sync.isShared.value) return sync.requestNext(true)
  const isLast = !next.value
  if (isLast && repeat.value !== 'RepeatAll') return closeAfterEnd()
  if (current.item.Type === 'Episode') {
    if (!settings.value.playNext) return closeAfterEnd()
    autoplayed++
    if (settings.value.stillWatchingAfter > 0 && autoplayed >= settings.value.stillWatchingAfter) {
      reportStop()
      asksStillWatching.value = true
      if (next.value) getReady(next.value.item, !isSmall.value, true)
      return
    }
  }
  advance(isLast ? 0 : index.value + 1, true)
}

function keepWatching() {
  asksStillWatching.value = false
  autoplayed = 0
  advance(Math.min(index.value + 1, queue.value.length - 1))
}
/** Music stays, so that it can be started again. */
function closeAfterEnd() { reportStop(); if (isMusic.value) { isPaused.value = true } else stop() }

function startBeating() { clearInterval(beat); beat = window.setInterval(tick, 250) }

function tick() {
  if (!isActive.value) return
  if (isPreparing.value && !error.value && openedAt && openedId === item.value?.Id) {
    const waited = Date.now() - openedAt
    const isStuck = engine.isSilent || (waited > STUCK && method.value === 'DirectStream')
    if (isStuck && !wasReopened) { wasReopened = true; openedAt = 0; return void reopen(lastPosition) }
    if (engine.isSilent) { openedAt = 0; return recover('Nothing came of the file.') }
    // A server that can't convert something may only ever answer with errors, which the player keeps trying to get past.
    if (waited > 75_000) { openedAt = 0; recover("The server didn't send anything to play.") }
  }
  const time = now()
  if (openedId === item.value?.Id && !engine.element.seeking && !engine.isEnded && time > 0) lastPosition = time
  batch(() => {
    if (openedId === item.value?.Id && engine.isOpen) { position.value = time; loadedTo.value = engine.loadedTo; measured.value = engine.length }
    noteStarted()
    currentSegment.value = segments.value.find((one) => time >= start(one) && time < end(one) - 1 && settings.value.segmentActions[one.Type ?? ''] === 'ask') ?? null
    const isNear = isUpNext(time)
    if (isNear && !showsUpNext.value) getReady(next.value!.item, !isSmall.value, true)
    else if (isFilm.value && hasStarted.value && !isPreparing.value && !sync.isActive.value && next.value && engine.loadedTo - time > 20) getReady(next.value.item, false, true)
    showsUpNext.value = isNear
    if (isLive.value && Date.now() - minute.value > 15_000) { minute.value = Date.now(); if ((date(program.value?.EndDate)?.getTime() ?? Infinity) < Date.now()) refreshProgram() }
  })
  if (isPreparing.value) return
  if (goesOnAt != null && measured.value > goesOnAt + 1) applySeek(goesOnAt)
  if (engine.watch() && !error.value) return void reopen(Math.max(lastPosition, time))
  if (hasReported) {
    // The server takes something for closed when it hears nothing about it for five minutes. A channel would be gone then, and music couldn't be started again with a remote control.
    if (!engine.isPaused || !hasPlace()) { if (Date.now() - lastReport >= (engine.isPaused ? 60_000 : 10_000)) report() }
    // Every report also saves the place, and someone may have gone on watching elsewhere while it's paused here.
    else if (isStale()) { hasReported = false; isForgotten = true }
  }
  if (engine.isPaused || sync.isShared.value) return
  const passing = segments.value.find((one) => time >= start(one) && time < end(one) - 1 && !skipped.has(one.Id ?? '') && settings.value.segmentActions[one.Type ?? ''] === 'skip')
  if (!passing) return
  if (!isLastPart(passing)) return leaveSegment(passing)
  // Nobody asked for the next one, so it's the end like any other: the sleep timer and everything else that's asked there still holds.
  engine.pause()
  lastPosition = duration.value
  finished()
}

/** Whether to show the next episode over the credits. */
function isUpNext(time: number) {
  if (!isFilm.value || dismissedUpNext.value || (repeat.value === 'RepeatOne' && !sync.isShared.value) || !settings.value.playNext || next.value?.item.Type !== 'Episode' || duration.value <= 300) return false
  const left = duration.value - time, credits = segments.value.findLast((one) => one.Type === 'Outro')
  if (left <= 0) return false
  return credits ? time >= start(credits) : left <= (duration.value > 2400 ? 40 : 30)
}

/** Finds out what a channel shows next once a programme ends. */
async function refreshProgram() {
  const id = item.value?.Id, mine = generation, fresh = id ? await client.value?.item(id).catch(() => null) : null
  if (fresh && mine === generation && item.value) item.value = { ...item.value, CurrentProgram: fresh.CurrentProgram }
}

// MARK: Telling the server

/** What was known about these isn't so anymore. Without any it's about all of them. */
const forget = (ids?: string[]) => readiness.forget(ids && (({ item }) => ids.includes(item.Id)))
const isStale = () => Date.now() - lastReport > 300_000

function makeReport(isWhole: boolean) {
  const current = entry.value, playing = source.value
  if (!current || !playing) return null
  const base = { ItemId: current.item.Id, MediaSourceId: playing.Id, PlaySessionId: session, LiveStreamId: held?.stream ?? undefined, PositionTicks: Math.round(lastPosition * TICKS), PlaylistItemId: `playlistItem${index.value}` }
  if (!isWhole) return base
  return {
    ...base, IsPaused: engine.isPaused, IsMuted: settings.value.muted, CanSeek: !isLive.value, VolumeLevel: Math.round(settings.value.volume), AudioStreamIndex: audioIndex.value, SubtitleStreamIndex: subtitleIndex.value ?? -1,
    PlayMethod: method.value, RepeatMode: repeat.value, PlaybackOrder: isShuffled.value ? 'Shuffle' : 'Default', NowPlayingQueue: queue.value.slice(0, 200).map((one, i) => ({ Id: one.item.Id, PlaylistItemId: `playlistItem${i}` })),
  }
}
function reportStart() {
  const made = hasReported ? null : makeReport(true)
  if (!made) return
  hasReported = true
  isForgotten = false
  lastReport = Date.now()
  opener?.post('/Sessions/Playing', {}, made).catch(() => {})
  if (item.value) playback.onStart(item.value)
}
function report() {
  if (!hasReported) return
  lastReport = Date.now()
  const time = now()
  if (time > 0 && !engine.isEnded) lastPosition = time
  const made = makeReport(true)
  if (made && opener) {
    const sent = opener.post('/Sessions/Playing/Progress', {}, made)
    sent.catch(() => {})
    rememberDownload(opener, made.ItemId, made.PositionTicks, false, sent)
  }
}

/** The server goes on converting until it's told that nobody is watching anymore. */
function stopEncoding() {
  if (!held) return
  release({ ...held, stream: null })
  held.encodes = false
}
function release({ owner, session, stream, encodes }: Held) {
  if (encodes && session) {
    const end = () => { owner.remove('/Videos/ActiveEncodings', { deviceId: owner.deviceId, playSessionId: session }).catch(() => {}) }
    end()
    // A piece that was asked for a moment before would start it all over.
    setTimeout(end, 3000)
  }
  if (stream) owner.post('/LiveStreams/Close', { liveStreamId: stream }).catch(() => {})
}
/** Ends all the server does for what's on. */
function letGo() { const now = held; held = null; if (now) release(now) }

/** Saves the place. It does nothing the second time. */
function reportStop() {
  const made = hasReported ? makeReport(false) : null, now = held
  if (!opener || !made) {
    letGo()
    if (isForgotten) { isForgotten = false; playback.onLibraryChange() }
    return
  }
  hasReported = false
  held = null
  forget([made.ItemId])
  lastStopped = { id: made.ItemId, at: Date.now() }
  const sent = opener.post('/Sessions/Playing/Stopped', {}, made)
  rememberDownload(opener, made.ItemId, made.PositionTicks, duration.value > 0 && lastPosition >= duration.value - 1, sent)
  told = sent.catch(() => {}).then(() => {
    // A channel counts its viewers, and this report already took one off. Closing it as well would take it away from someone else.
    if (now) release({ ...now, stream: null })
    // The server takes a while over this, and forgets what has begun since.
    if (hasReported) report()
    playback.onLibraryChange()
  })
}

/** The tab is being closed, and only what's sent with `keepalive` still gets out. */
function lastWords() {
  const owner = opener, made = hasReported ? makeReport(false) : null, now = held
  if (!owner) return
  hasReported = false
  held = null
  const say = (method: string, path: string, body?: object) => fetch(owner.base + path, { method, credentials: 'omit', redirect: 'error', headers: { Authorization: owner.authorization, 'Content-Type': 'application/json' }, body: body && JSON.stringify(body), keepalive: true }).catch(() => {})
  if (made) rememberDownload(owner, made.ItemId, made.PositionTicks, false)
  if (made) say('POST', '/Sessions/Playing/Stopped', made); else if (now?.stream) say('POST', `/LiveStreams/Close?liveStreamId=${encodeURIComponent(now.stream)}`)
  if (now?.encodes && now.session) say('DELETE', `/Videos/ActiveEncodings?deviceId=${encodeURIComponent(owner.deviceId)}&playSessionId=${now.session}`)
}

// MARK: The window

/** iPhones only let the video itself fill the screen, with their own controls over it. */
const canFillScreen = () => !!document.documentElement.requestFullscreen
const isFullScreen = signal(false)
function goFullScreen(isOn: boolean) {
  if (canFillScreen()) (isOn ? document.documentElement.requestFullscreen({ navigationUI: 'hide' }) : document.fullscreenElement ? document.exitFullscreen() : Promise.resolve()).catch(() => {})
  // An iPhone only takes a video that has begun to load, and says so with an error.
  else if (isOn) try { (engine.video as any).webkitEnterFullscreen?.() } catch { /* It stays in the page. */ }
}
const toggleFullScreen = () => goFullScreen(!isFullScreen.value)

const canBeSmall = () => document.pictureInPictureEnabled || !!(engine.video as any).webkitSupportsPresentationMode?.('picture-in-picture')
async function toggleSmall() {
  const video = engine.video as any
  try {
    if (video.webkitSupportsPresentationMode?.('picture-in-picture')) video.webkitSetPresentationMode(video.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture')
    else if (document.pictureInPictureElement) await document.exitPictureInPicture()
    else await video.requestPictureInPicture()
  } catch { message.value = "Your browser didn't open the small window." }
}
function leaveSmall() {
  const video = engine.video as any
  isSmall.value = false
  if (document.pictureInPictureElement) document.exitPictureInPicture().catch(() => {}); else if (video.webkitPresentationMode === 'picture-in-picture') video.webkitSetPresentationMode('inline')
}

if (typeof document !== 'undefined') {
  document.addEventListener('fullscreenchange', () => { isFullScreen.value = !!document.fullscreenElement })
  addEventListener('pagehide', lastWords)
  // The screen stays on while a video plays.
  let lock: WakeLockSentinel | null = null
  const stayAwake = async () => {
    const wants = isFilm.value && !isPaused.value && !document.hidden
    if (wants && !lock) { try { lock = await navigator.wakeLock?.request('screen') ?? null; lock?.addEventListener('release', () => { lock = null }) } catch { /* It isn't allowed when power is low. */ } } else if (!wants && lock) { lock.release().catch(() => {}); lock = null }
  }
  effect(() => { isFilm.value; isPaused.value; stayAwake() })
  effect(() => { streaming.value = isFilm.value && !localMedia.value && !error.value && (isPreparing.value || !isPaused.value) })
  document.addEventListener('visibilitychange', stayAwake)
  if (settings.value.rememberSpeed) speed.value = settings.value.speed
  // SyncPlay needs this file and is needed by it, so it's only there a moment later.
  queueMicrotask(() => effect(applyRate))
}

export const playback = {
  queue, index, entry, item, source, method, error, isPreparing, isHalted, hasStarted, hasPicture, isPaused, offersPlay, isWaiting, position, loadedTo, duration, segments, lyrics, chapters,
  audioIndex, subtitleIndex, secondSubtitleIndex, audioDelay, subtitleDelay, speed, canChangeSpeed, pace, repeat, isShuffled, bitrateLimit, fit, sleepTimer, asksStillWatching, dismissedUpNext, currentSegment, showsUpNext, showsPlayer, isSmall, isFullScreen, isBlocked, message,
  isActive, isAudio: isMusic, isVideo: isFilm, isLive, program, programProgress, next: goNext, nextEntry: next, hasNext, hasPrevious,
  /** Between choosing something and seeing it, and whenever it runs dry. */
  isBuffering: computed(() => isPreparing.value || isWaiting.value),
  /** Has to run in the touch itself, when something plays only after asking the server for it. */
  unlock: () => engine.unlock(),
  isGrowing, now, play, playList, playNext, addToQueue, remove, move, jump, clearUpcoming, updateQueue, applyOrder, replaceQueue, load, reload, stop, leave, renew, locate, pause, resume, toggle, applyPause: () => engine.pause(), applyPlay, applySeek, seek, skip, step, previous, goPrevious, nextChapter, previousChapter,
  skipSegment, setSpeed, rush, setVolume, setMuted, setRepeat, cycleRepeat, toggleShuffle, setBitrate, setSleepTimer, keepWatching, selectAudio, selectSubtitle, burnSubtitle, setAudioDelay, refreshStreams, applySound,
  isAtHome: () => isAtHome, getReady, forget, closeReady: () => readiness.close(), readyFor: (target: Item) => readiness.state(client.peek()!, target),
  setSubtitleDelay: (seconds: number) => { subtitleDelay.value = Math.round(seconds * 10) / 10 },
  isBurnt: () => burnt,
  goFullScreen, toggleFullScreen, canFillScreen, canBeSmall, toggleSmall,
  canSetVolume: !isIOS,
  /** What someone set for all their devices. */
  configuration: (): UserConfiguration | undefined => undefined,
  /** Called when something starts, and when a watched state or place changed. */
  onStart: (_item: Item) => {},
  onLibraryChange: () => {},
}


