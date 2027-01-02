// Watching together: keeps playback in step with everyone else in a group.
import { computed, signal } from '@preact/signals'
import { date } from '../api/item'
import type { Message } from '../api/socket'
import { TICKS, type Item, type SyncGroup } from '../api/types'
import { client } from '../state/accounts'
import { Drift, GroupClock, type Timestamps } from './group-clock'
import { engine, playback } from './playback'

interface Command { GroupId?: string; PlaylistItemId?: string; When?: string; PositionTicks?: number; Command: string; EmittedAt?: string }
interface QueueInfo { Reason?: string; LastUpdate?: string; Playlist: { ItemId: string; PlaylistItemId: string }[]; PlayingItemIndex: number; StartPositionTicks?: number; IsPlaying?: boolean; ShuffleMode?: string; RepeatMode?: string }

let groupId: string | null = null
let leftGroupId: string | null = null
const groupName = signal<string | null>(null), participants = signal<string[]>([]), groups = signal<SyncGroup[]>([])
const isWaiting = signal(false)
/** Closed the video but stayed in the group, which carries on without this device. */
const isAway = signal(false)
const lastQueue = signal<QueueInfo | null>(null)
const isActive = computed(() => groupName.value !== null)
/** Whether what's playing here is the group's. Music from before stays this device's own until the group has something on. */
const isShared = computed(() => isActive.value && !isAway.value && lastQueue.value !== null)
/** There's something on that this device can come back to. */
const canRejoin = computed(() => isAway.value && lastQueue.value !== null)

let playlist: string[] = [], lastCommand: Command | null = null, lastQueueUpdate = 0, entrySince = 0
/** A queue edit can replace the list being fetched without replacing the opening or its commands. */
let opening: { start: number; turn: number; loadingFile: boolean; resuming: boolean } | null = null
/** Don't open a queue update while the server is still letting this player back in. */
let rejoining: symbol | null = null
/** The connection was cut and there's a new one, but the server hasn't let this device back in yet. */
let returning: symbol | null = null
let awaitingSnapshot = false
/** Goes up with each new list that the group gets. */
let newLists = 0
/** Goes up each time the server lets this device into a group, and with each list that this device gives one. */
let joins = 0, offers = 0
/** Goes up with each command, so that one that's overtaken stops. */
let turn = 0
let clock = new GroupClock(), stopClock = () => {}, stopWatching = () => {}
let scheduled = 0, pending: Command | null = null
/** Media seconds at a known instant on the group clock. */
let playing: { position: number; when: number } | null = null
let ready: (() => void) | null = null, stalled = 0, buffering: Promise<unknown> | null = null
let correction = 0, drift = new Drift()
const isStarting = signal(false)

const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))
function currentEntry() {
  const info = lastQueue.value
  return info?.Playlist[info.PlayingItemIndex]?.PlaylistItemId
}
const send = (action: string, body?: unknown) => client.value?.syncPlay(action, body).catch(() => {}) ?? Promise.resolve()
const serverTime = () => clock.now()

// MARK: Joining and leaving

const create = (name: string) => client.value!.syncPlay('New', { GroupName: name })
function join(group: Pick<SyncGroup, 'GroupId'>) {
  if (leftGroupId === group.GroupId) leftGroupId = null
  return client.value!.syncPlay('Join', { GroupId: group.GroupId })
}
function leave() {
  send('Leave')
  reset(true)
}
async function lookUp() {
  const owner = client.peek()
  const found = await owner?.syncGroups().catch(() => null)
  if (found && client.peek() === owner) groups.value = found
}

const say = (text: string) => { playback.message.value = text }

/** The server takes a device out of its group when the connection is cut. This brings it back in, at the point the others are at, once the server knows what this device can do. */
async function reconnect(announced?: Promise<unknown>) {
  const id = groupId
  if (!isActive.value || !id) return
  // They'd all have to wait for someone who isn't watching anymore.
  if (isAway.value) { leave(); return say("You're not watching together anymore.") }
  const attempt = returning = Symbol()
  await announced
  if (returning !== attempt || groupId !== id) return
  try { await join({ GroupId: id }) } catch { if (returning === attempt && groupId === id) { reset(); say("You're not watching together anymore.") } }
}

/** The group's video was closed or failed here. Don't hold everyone else up waiting for this device. */
function stepAway() {
  if (!isShared.value) return
  seeks = null
  isAway.value = true
  returning = null
  rejoining = null
  opening = null
  cancelCommand()
  send('SetIgnoreWait', { IgnoreWait: true })
}

function playbackFailed() {
  // While the next entry is being looked up, errors still belong to the old file.
  if (!opening || opening.loadingFile) stepAway()
}

/** Goes back to what the group is watching, at the point they're at. */
async function rejoin() {
  const info = lastQueue.value
  if (!canRejoin.value || !info) return
  isAway.value = false
  const attempt = rejoining = Symbol()
  beginOpening((info.StartPositionTicks ?? 0) / TICKS)
  await send('SetIgnoreWait', { IgnoreWait: false })
  if (rejoining !== attempt) return
  rejoining = null
  if (lastQueue.value && opening) await load(lastQueue.value)
}

/** Where the group is now, going by the last thing the server said. */
function placeOf(command: Command) {
  const start = (command.PositionTicks ?? 0) / TICKS, when = date(command.When)
  return command.Command === 'Unpause' && when ? start + Math.max(0, serverTime() - when.getTime()) / 1000 : start
}

function reset(leaving = false) {
  // Losing membership after Back also ends the option to return in place.
  if ((leaving || isAway.value) && groupId) leftGroupId = groupId
  seeks = null
  opening = null
  rejoining = null
  awaitingSnapshot = false
  groupId = null; groupName.value = null; participants.value = []; isWaiting.value = false; isAway.value = false; lastQueue.value = null
  playlist = []; lastCommand = null; lastQueueUpdate = entrySince = 0; returning = null
  cancelCommand()
  stopClock()
  stopWatching()
}

// MARK: Messages from the server

function handle({ type, data }: Message) {
  if (type === 'SyncPlayCommand') return obey(data)
  if (groupId && data?.GroupId && data.GroupId !== groupId && ['PlayQueue', 'StateUpdate', 'UserJoined', 'UserLeft', 'GroupLeft'].includes(data.Type)) return
  const about = data?.Data
  switch (data?.Type) {
    case 'GroupJoined': {
      const id = about?.GroupId ?? data.GroupId ?? null
      // An earlier Join can still be acknowledged after Leave.
      if (id && id === leftGroupId) return
      if (groupId && groupId !== id) reset()
      if (!isActive.value) clock = new GroupClock()
      returning = null
      awaitingSnapshot = true
      if (isAway.value) send('SetIgnoreWait', { IgnoreWait: true })
      joins++
      groupId = id
      groupName.value = about?.GroupName ?? 'Group'
      participants.value = about?.Participants ?? []
      startClock()
      watchBuffering()
      // Whoever starts a group brings along what they're already watching.
      if (!isAway.value && playback.isVideo.value && participants.value.length <= 1 && !lastQueue.value) setQueue(playback.queue.value.map((one) => one.item.Id), playback.index.value, playback.now()).catch((problem) => { say((problem as Error).message) })
      break
    }
    case 'UserJoined': if (about && !participants.value.includes(about)) { participants.value = [...participants.value, about]; say(`${about} joined`) } break
    case 'UserLeft': if (about) { participants.value = participants.value.filter((one) => one !== about); say(`${about} left`) } break
    case 'GroupDoesNotExist': if (isActive.value) say('The group has ended.'); reset(); break
    case 'GroupLeft': reset(); break
    // Anything that's asked between the new connection and coming back in gets this answer.
    case 'NotInGroup': if (!returning) reset(); break
    case 'LibraryAccessDenied': say("You don't have access to what this group is watching."); reset(); break
    case 'StateUpdate': isWaiting.value = about?.State === 'Waiting'; break
    case 'PlayQueue': if (about) follow(about); break
    default:
  }
}

async function follow(info: QueueInfo) {
  if (!isActive.value) return
  // Even an out-of-date reply to Join counts as its snapshot.
  const snapshot = awaitingSnapshot
  awaitingSnapshot = false
  const stamp = date(info.LastUpdate)?.getTime()
  if (stamp) { if (stamp < lastQueueUpdate) return; lastQueueUpdate = stamp }
  const before = lastQueue.value
  const previous = before?.Playlist[before.PlayingItemIndex], isNew = (info.Reason ?? 'NewPlaylist') === 'NewPlaylist'
  if (isNew) newLists++
  lastQueue.value = info.Playlist.length ? info : null
  if (!info.Playlist[info.PlayingItemIndex]) {
    playlist = []
    seeks = null
    opening = null
    cancelCommand()
    lastCommand = null
    return
  }
  const current = info.Playlist[info.PlayingItemIndex]
  const changesItem = isNew || ['SetCurrentItem', 'NextItem', 'PreviousItem'].includes(info.Reason!)
    || previous?.PlaylistItemId !== current.PlaylistItemId || previous?.ItemId !== current.ItemId
  if (changesItem) {
    lastCommand = null
    entrySince = stamp ?? 0
  }
  // Someone picked something new, so everyone's in again.
  if (isAway.value) {
    // A late Join sends the existing playlist too. Closing still takes precedence.
    if (isNew && !snapshot) await rejoin()
    return
  }
  if (changesItem) beginOpening((info.StartPositionTicks ?? 0) / TICKS)
  if (!rejoining) await load(info)
}

function beginOpening(start: number) {
  seeks = null
  cancelCommand()
  opening = { start, turn, loadingFile: false, resuming: !!rejoining }
}

async function load(info: QueueInfo) {
  playback.applyOrder(info.RepeatMode, info.ShuffleMode === 'Shuffle')
  const expected = opening
  const items = await itemsOf(info)
  // A closed video can be reopened with the very same list while the first lookup is still running.
  if (lastQueue.value !== info || isAway.value || (opening && opening !== expected)) return
  playlist = info.Playlist.map((one) => one.PlaylistItemId)
  const mine = opening
  if (!mine || mine.loadingFile) return playback.updateQueue(items, info.PlayingItemIndex)
  mine.loadingFile = true
  const start = mine.resuming && lastCommand && lastCommand.PlaylistItemId === currentEntry() ? placeOf(lastCommand) : mine.start
  await playback.replaceQueue(items, info.PlayingItemIndex, start, true)
  if (opening !== mine) return
  opening = null
  if (mine.turn === turn) return sendReady(start)
  // A seek may have arrived while the new file was opening.
  if (pending) schedule()
}

async function itemsOf(info: QueueInfo): Promise<Item[]> {
  const ids = info.Playlist.map((one) => one.ItemId.replaceAll('-', '')), known = new Map(playback.queue.value.map((one) => [one.item.Id, one.item]))
  const missing = [...new Set(ids.filter((id) => !known.has(id)))]
  await client.value?.byId(missing, known).catch(() => {})
  return ids.map((id) => known.get(id) ?? { Id: id })
}

function cancelCommand() {
  turn++
  clearTimeout(scheduled)
  scheduled = 0
  pending = null
  playing = null
  ready = null
  buffering = null
  isStarting.value = false
  stalled = 0
  drift = new Drift()
  adjust(0)
}

function obey(command: Command) {
  if (!isActive.value || !command || (command.GroupId && command.GroupId !== groupId) || !['Unpause', 'Pause', 'Seek', 'Stop'].includes(command.Command)) return
  const entry = currentEntry()
  const emitted = date(command.EmittedAt)?.getTime(), previous = date(lastCommand?.EmittedAt)?.getTime()
  if (emitted != null && (emitted < entrySince || (previous != null && emitted < previous))) return
  if (command.Command !== 'Stop') {
    if (!entry || (command.PlaylistItemId != null && command.PlaylistItemId !== entry)) return
    if (!command.PlaylistItemId) command = { ...command, PlaylistItemId: entry }
  }
  if (lastCommand && command.Command === lastCommand.Command && command.PlaylistItemId === lastCommand.PlaylistItemId
    && command.PositionTicks === lastCommand.PositionTicks && command.When === lastCommand.When && command.EmittedAt === lastCommand.EmittedAt) return
  lastCommand = command
  clock.observe(emitted)
  if (isAway.value) return
  cancelCommand()
  pending = command
  schedule()
}

/** A timer may wake up late, or a better clock reading may move the deadline. */
function schedule() {
  const command = pending
  if (!command) return
  clearTimeout(scheduled)
  scheduled = 0
  if (command.Command !== 'Stop' && (opening || playback.isPreparing.value)) return
  const when = date(command.When)?.getTime(), delay = when ? when - serverTime() : 0
  if (delay > 1) {
    isStarting.value = command.Command === 'Unpause'
    scheduled = window.setTimeout(schedule, Math.min(delay, 1000))
    return
  }
  pending = null
  isStarting.value = false
  const target = placeOf(command)
  switch (command.Command) {
    case 'Unpause':
      if (Math.abs(playback.now() - target) > 0.45 && !playback.isLive.value) playback.applySeek(target)
      if (when) playing = { position: (command.PositionTicks ?? 0) / TICKS, when }
      playback.applyPlay()
      break
    case 'Pause':
      playback.applyPause()
      if (Math.abs(playback.now() - target) > 0.025 && !playback.isLive.value) playback.applySeek(target)
      break
    case 'Seek':
      playback.applyPause()
      if (seeks && Math.abs(seeks.target - target) < 0.01) seeks.until = 0
      if (!playback.isLive.value && Math.abs(playback.now() - target) > 0.001) playback.applySeek(target)
      sendReady(target)
      break
    // An empty group can send Stop while this device is playing its own music.
    case 'Stop': if (isShared.value) playback.stop(); break
  }
}

/** A small speed change lets a late decoder catch up without dropping a scene. */
function adjust(rate: number) {
  if (correction === rate) return
  correction = rate
  playback.rush(rate || null)
}
function align() {
  if (!playing || !isShared.value || playback.isLive.value || engine.isPaused || engine.isEnded || engine.element.seeking || playback.isBuffering.value || playback.isBlocked.value || engine.element.readyState < 3) {
    drift.reset()
    return adjust(0)
  }
  const target = playing.position + (serverTime() - playing.when) / 1000
  if (target < 0 || (playback.duration.value && target >= playback.duration.value)) return adjust(0)
  const change = drift.sample(target, playback.now(), correction || 1, performance.now())
  if (change !== 'seek') return adjust(change === 1 ? 0 : change)
  adjust(0)
  playback.applySeek(target)
}

// MARK: Requests

/** How much of a long list a group gets. The server looks at each item for everyone in it, and that takes seconds for a thousand. */
export const NEAR = { before: 50, after: 250 }
/** How many seconds a new list has to come back in, once the server has it. */
export const patience = { seconds: 10 }
/**
 * Gives the group something new to play. It comes back from the server like a list that anyone else chose.
 * The server doesn't say when it won't have it, for one because someone in the group may not see it. Then nothing comes back.
 * False when there turned out to be no group anymore.
 */
async function setQueue(ids: string[], at: number, position: number): Promise<boolean> {
  const mine = ++offers, from = Math.max(0, at - NEAR.before)
  let before = 0, sentIn = 0, end = 0
  const offer = async () => {
    before = newLists
    sentIn = joins
    await client.value!.syncPlay('SetNewQueue', { PlayingQueue: ids.slice(from, at + NEAR.after), PlayingItemPosition: at - from, StartPositionTicks: Math.round(position * TICKS) })
    end = Date.now() + patience.seconds * 1000
  }
  for (await offer(); isActive.value && Date.now() < end; await wait(100)) {
    if (mine !== offers) return true
    // The connection was cut, and it was sent before this device was back in. The list that came with that is the one from before.
    if (joins !== sentIn) await offer(); else if (newLists !== before) return true
  }
  if (isActive.value) throw new Error("The group can't play this. Someone in it may not have access.")
  return false
}
function lostContact() {
  leave()
  say('Lost contact with the group.')
}

function control(action: string, body?: unknown) {
  const owner = client.peek(), mine = turn
  owner?.syncPlay(action, body).catch(() => {
    if (mine === turn && owner === client.peek() && !returning) lostContact()
  })
}

/** The buttons react on this device while the server chooses the common start time. */
function requestPlay() {
  isStarting.value = true
  control('Unpause')
}
function requestPause() {
  cancelCommand()
  playback.applyPause()
  control('Pause')
}

// Keep at most one request in flight. An older one arriving last would move everybody back.
interface Seeks { owner: NonNullable<typeof client.value>; target: number; until: number; sending: boolean }
let seeks: Seeks | null = null
function pendingSeek() {
  return seeks && seeks.owner === client.peek() && performance.now() < seeks.until ? seeks.target : null
}
async function requestSeek(time: number) {
  const owner = client.peek()
  if (!owner || !isShared.value || playback.error.value) return
  if (!seeks || owner !== seeks.owner) seeks = { owner, target: time, until: 0, sending: false }
  const batch = seeks
  batch.target = time
  batch.until = performance.now() + 3000
  cancelCommand()
  playback.applyPause()
  playback.applySeek(time)
  if (batch.sending) return
  batch.sending = true
  while (batch === seeks && owner === client.peek()) {
    const target = batch.target
    try { await owner.syncPlay('Seek', { PositionTicks: Math.round(target * TICKS) }) }
    catch {
      if (batch === seeks && owner === client.peek() && !returning && target === batch.target && batch.until) lostContact()
    }
    if (target === batch.target) break
  }
  batch.sending = false
}

const stateOf = (isPlaying: boolean) => ({ When: new Date(serverTime()).toISOString(), PositionTicks: Math.round(playback.now() * TICKS), IsPlaying: isPlaying, PlaylistItemId: currentEntry() })

/** Wait for the actual frame. Reporting the old position makes Jellyfin seek again. */
function sendReady(target: number) {
  const start = performance.now()
  ready = () => {
    const elapsed = performance.now() - start
    if (playback.error.value) return stepAway()
    // Never report an old frame as Ready. Stop holding up everyone else if the seek fails.
    if (playback.isPreparing.value || playback.isBuffering.value || engine.element.seeking ||
      (!playback.isLive.value && !engine.isEnded && (engine.element.readyState < 3 || Math.abs(playback.now() - target) >= 0.3))) {
      if (elapsed >= 30_000) { stepAway(); say("Couldn't reach the group's position.") }
      return
    }
    ready = null
    if (currentEntry()) control('Ready', stateOf(false))
  }
  ready()
}

function watchBuffering() {
  stopWatching()
  const check = () => {
    if (pending && !scheduled) return schedule()
    if (ready) return ready()
    if (!playing || !isShared.value || !currentEntry()) return
    if (playback.isBuffering.value || engine.element.seeking) {
      stalled ||= performance.now()
      if (!buffering && performance.now() - stalled > 500) buffering = send('Buffering', stateOf(!engine.isPaused))
    } else {
      stalled = 0
      if (buffering) {
        const mine = turn
        playing = null
        buffering.then(() => {
          if (mine !== turn) return
          // Jellyfin may start everyone else from this report without sending
          // the recovering player a new command. Its old timeline is obsolete.
          const report = stateOf(!engine.isPaused)
          if (report.IsPlaying) playing = { position: report.PositionTicks / TICKS, when: Date.parse(report.When) }
          control('Ready', report)
        })
        buffering = null
      }
    }
  }
  const stop = playback.isBuffering.subscribe(check)
  const watcher = window.setInterval(() => { check(); align() }, 200)
  stopWatching = () => { stop(); clearInterval(watcher) }
}

function startClock() {
  stopClock()
  const controller = new AbortController()
  let timer = 0, count = 0
  const measure = async () => {
    const sent = performance.now()
    const answer = await client.value?.get<Timestamps>('/GetUtcTime', {}, controller.signal).catch(() => null)
    if (controller.signal.aborted) return
    const ping = answer && clock.measure(sent, performance.now(), answer)
    if (ping != null) {
      send('Ping', { Ping: ping })
      if (pending) schedule()
    }
    timer = window.setTimeout(measure, ++count < 4 ? 150 : 15_000)
  }
  const wake = () => { if (!document.hidden) startClock() }
  document.addEventListener('visibilitychange', wake)
  addEventListener('pageshow', wake)
  stopClock = () => {
    clearTimeout(timer)
    controller.abort()
    document.removeEventListener('visibilitychange', wake)
    removeEventListener('pageshow', wake)
  }
  measure()
}

export const sync = {
  groupName, participants, groups, isWaiting, isActive, isShared, isAway, canRejoin,
  create, join, leave, lookUp, reconnect, stepAway, playbackFailed, rejoin, handle, setQueue,
  reset() { reset(); leftGroupId = null; groups.value = [] },
  requestPlay, requestPause, requestSeek, pendingSeek, isStarting,
  requestItem: (at: number) => { const entry = playlist[at]; if (entry) send('SetPlaylistItem', { PlaylistItemId: entry }) },
  // Changes to the list go to everyone, and come back from the server like anyone else's.
  requestMore: (ids: string[], isNext: boolean) => { send('Queue', { ItemIds: ids, Mode: isNext ? 'QueueNext' : 'Queue' }) },
  requestRemoval: (places: number[]) => { const ids = places.flatMap((at) => playlist[at] ?? []); if (ids.length) send('RemoveFromPlaylist', { PlaylistItemIds: ids, ClearPlaylist: false, ClearPlayingItem: false }) },
  requestMove: (from: number, to: number) => { const entry = playlist[from]; if (entry) send('MovePlaylistItem', { PlaylistItemId: entry, NewIndex: to }) },
  requestRepeat: (mode: string) => { send('SetRepeatMode', { Mode: mode }) }, requestShuffle: (isOn: boolean) => { send('SetShuffleMode', { Mode: isOn ? 'Shuffle' : 'Sorted' }) },
  // An old file can still end while we're fetching the next one. The buttons always address the current group entry.
  requestNext: (automatic = false) => { if ((!automatic || !opening) && currentEntry()) send('NextItem', { PlaylistItemId: currentEntry() }) },
  requestPrevious: () => { if (currentEntry()) send('PreviousItem', { PlaylistItemId: currentEntry() }) },
}
