// Watching together: keeps playback in step with everyone else in a group.
import { computed, signal } from '@preact/signals'
import { date } from '../api/item'
import type { Message } from '../api/socket'
import { TICKS, type Item, type SyncGroup } from '../api/types'
import { client } from '../state/accounts'
import { playback } from './playback'

interface Command { PlaylistItemId?: string; When?: string; PositionTicks?: number; Command: string; EmittedAt?: string }
interface QueueInfo { Reason?: string; LastUpdate?: string; Playlist: { ItemId: string; PlaylistItemId: string }[]; PlayingItemIndex: number; StartPositionTicks?: number; IsPlaying?: boolean; ShuffleMode?: string; RepeatMode?: string }

let groupId: string | null = null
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

let playlist: string[] = [], offset = 0, lastCommand: Command | null = null, lastQueueUpdate = 0, waitsForReady = false
/** What the group is on hasn't been opened here yet. It stays so when a newer list comes in before that. */
let hasToLoad = false
/** The connection was cut and there's a new one, but the server hasn't let this device back in yet. */
let isReturning = false
/** Goes up with each new list that the group gets. */
let newLists = 0
/** Goes up each time the server lets this device into a group, and with each list that this device gives one. */
let joins = 0, offers = 0
/** Goes up with each command, so that one that's overtaken stops. */
let turn = 0, clock = 0, watcher = 0

const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))
const currentEntry = () => playlist[playback.index.value]
const send = (action: string, body?: unknown) => client.value?.syncPlay(action, body).catch(() => {}) ?? Promise.resolve()
const serverTime = () => Date.now() + offset

// MARK: Joining and leaving

const create = (name: string) => client.value!.syncPlay('New', { GroupName: name })
const join = (group: Pick<SyncGroup, 'GroupId'>) => client.value!.syncPlay('Join', { GroupId: group.GroupId })
function leave() { send('Leave'); reset() }
async function lookUp() { groups.value = await client.value?.syncGroups().catch(() => null) ?? groups.value }

const say = (text: string) => { playback.message.value = text }

/** The server takes a device out of its group when the connection is cut. This brings it back in, at the point the others are at, once the server knows what this device can do. */
async function reconnect(announced?: Promise<unknown>) {
  const id = groupId
  if (!isActive.value || !id) return
  // They'd all have to wait for someone who isn't watching anymore.
  if (isAway.value) { leave(); return say("You're not watching together anymore.") }
  isReturning = true
  await announced
  if (!isReturning || groupId !== id) return
  try { await join({ GroupId: id }) } catch { if (groupId === id) { reset(); say("You're not watching together anymore.") } }
}

/** The group's video was closed here. Without this the server would hold everyone else up waiting for this device. */
function stepAway() {
  if (!isShared.value) return
  isAway.value = true
  waitsForReady = false
  hasToLoad = false
  turn++
  send('SetIgnoreWait', { IgnoreWait: true })
}

/** Goes back to what the group is watching, at the point they're at. */
async function rejoin() {
  const info = lastQueue.value, command = lastCommand
  if (!canRejoin.value || !info) return
  isAway.value = false
  hasToLoad = true
  playback.applyOrder(info.RepeatMode, info.ShuffleMode === 'Shuffle')
  await send('SetIgnoreWait', { IgnoreWait: false })
  const isCurrent = command?.PlaylistItemId === info.Playlist[info.PlayingItemIndex]?.PlaylistItemId
  if (!await load(info, command && isCurrent ? placeOf(command) : (info.StartPositionTicks ?? 0) / TICKS) || command?.Command !== 'Unpause') return
  for (let i = 0; i < 200 && playback.isBuffering.value; i++) await wait(100)
  // A newer command has already put it right.
  if (command === lastCommand) { playback.applySeek(placeOf(command)); playback.applyPlay() }
}

/** Where the group is now, going by the last thing the server said. */
function placeOf(command: Command) {
  const start = (command.PositionTicks ?? 0) / TICKS, when = date(command.When)
  return command.Command === 'Unpause' && when ? start + Math.max(0, serverTime() - when.getTime()) / 1000 : start
}

function reset() {
  groupId = null; groupName.value = null; participants.value = []; isWaiting.value = false; isAway.value = false; lastQueue.value = null
  playlist = []; lastCommand = null; lastQueueUpdate = 0; waitsForReady = false; hasToLoad = false; isReturning = false
  turn++
  clearTimeout(clock)
  clearInterval(watcher)
}

// MARK: Messages from the server

function handle({ type, data }: Message) {
  if (type === 'SyncPlayCommand') return obey(data)
  const about = data?.Data
  switch (data?.Type) {
    case 'GroupJoined':
      isReturning = false
      joins++
      groupId = about?.GroupId ?? null
      groupName.value = about?.GroupName ?? 'Group'
      participants.value = about?.Participants ?? []
      startClock()
      watchBuffering()
      // Whoever starts a group brings along what they're already watching.
      if (playback.isVideo.value && participants.value.length <= 1 && !lastQueue.value) setQueue(playback.queue.value.map((one) => one.item.Id), playback.index.value, playback.now()).catch((problem) => { say((problem as Error).message) })
      break
    case 'UserJoined': if (about && !participants.value.includes(about)) { participants.value = [...participants.value, about]; say(`${about} joined`) } break
    case 'UserLeft': if (about) { participants.value = participants.value.filter((one) => one !== about); say(`${about} left`) } break
    case 'GroupDoesNotExist': if (isActive.value) say('The group has ended.'); reset(); break
    case 'GroupLeft': reset(); break
    // Anything that's asked between the new connection and coming back in gets this answer.
    case 'NotInGroup': if (!isReturning) reset(); break
    case 'LibraryAccessDenied': say("You don't have access to what this group is watching."); reset(); break
    case 'StateUpdate': isWaiting.value = about?.State === 'Waiting'; break
    case 'PlayQueue': if (about) follow(about); break
    default:
  }
}

async function follow(info: QueueInfo) {
  if (!isActive.value) return
  // Updates can arrive out of order.
  const stamp = date(info.LastUpdate)?.getTime()
  if (stamp) { if (stamp < lastQueueUpdate) return; lastQueueUpdate = stamp }
  const previous = currentEntry(), isNew = (info.Reason ?? 'NewPlaylist') === 'NewPlaylist'
  if (isNew) newLists++
  lastQueue.value = info.Playlist.length ? info : null
  playlist = info.Playlist.map((one) => one.PlaylistItemId)
  if (!info.Playlist[info.PlayingItemIndex]) return
  if (isAway.value && !isNew) return
  if (isNew || ['SetCurrentItem', 'NextItem', 'PreviousItem'].includes(info.Reason!) || previous !== playlist[info.PlayingItemIndex]) hasToLoad = true
  // Someone picked something new, so everyone's in again.
  if (isAway.value) {
    isAway.value = false
    await send('SetIgnoreWait', { IgnoreWait: false })
    if (!isLatest(info)) return
  }
  playback.applyOrder(info.RepeatMode, info.ShuffleMode === 'Shuffle')
  const start = (info.StartPositionTicks ?? 0) / TICKS
  if (hasToLoad) { if (await load(info, start)) await sendReady(start) } else {
    const items = await itemsOf(info)
    if (isLatest(info)) playback.updateQueue(items, info.PlayingItemIndex)
  }
}
/** Finding out about the items takes a moment. By then a newer list may be here, or the video was closed. */
const isLatest = (info: QueueInfo) => lastQueue.value === info && !isAway.value

let loads = 0
/** Opens what the group is on. Says whether that's still what it's on afterwards. */
async function load(info: QueueInfo, start: number) {
  const mine = ++loads
  waitsForReady = true
  // Nobody needs to hear anymore that what was on before is ready.
  turn++
  const items = await itemsOf(info)
  if (!isLatest(info)) return false
  hasToLoad = false
  await playback.replaceQueue(items, info.PlayingItemIndex, start, true)
  return mine === loads && isActive.value && !isAway.value
}

async function itemsOf(info: QueueInfo): Promise<Item[]> {
  const ids = info.Playlist.map((one) => one.ItemId.replaceAll('-', '')), known = new Map(playback.queue.value.map((one) => [one.item.Id, one.item]))
  const missing = [...new Set(ids.filter((id) => !known.has(id)))]
  await client.value?.byId(missing, known).catch(() => {})
  return ids.map((id) => known.get(id) ?? { Id: id })
}

async function obey(command: Command) {
  if (!isActive.value || !command || (lastCommand && JSON.stringify(command) === JSON.stringify(lastCommand))) return
  lastCommand = command
  if (isAway.value) return
  if (command.PlaylistItemId && command.Command !== 'Stop' && command.PlaylistItemId !== currentEntry()) return
  const mine = ++turn, delay = (date(command.When)?.getTime() ?? serverTime()) - serverTime(), target = (command.PositionTicks ?? 0) / TICKS
  if (delay > 0) await wait(delay)
  if (mine !== turn) return
  waitsForReady = false
  switch (command.Command) {
    case 'Unpause': {
      // Arriving late means the others are already ahead.
      const expected = target + Math.max(0, -delay) / 1000
      if (Math.abs(playback.now() - expected) > 0.4) playback.applySeek(expected)
      playback.applyPlay()
      break
    }
    case 'Pause':
      playback.applyPause()
      if (Math.abs(playback.now() - target) > 0.1) playback.applySeek(target)
      break
    case 'Seek':
      playback.applyPause()
      playback.applySeek(target)
      waitsForReady = true
      await sendReady(target)
      break
    // It's also what someone hears who joins a group with nothing on. What they have on themselves is their own.
    case 'Stop': if (isShared.value) playback.stop(); break
    default:
  }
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
/** Asks the group for what a button does. When the server can't be reached, it's better done here alone than not at all. */
const request = (action: string, body: unknown, alone: () => void) => { client.value?.syncPlay(action, body).catch(alone) }
const stateOf = (isPlaying: boolean) => ({ When: new Date(serverTime()).toISOString(), PositionTicks: Math.round(playback.now() * TICKS), IsPlaying: isPlaying, PlaylistItemId: currentEntry() })

/**
 * Tells the group that this device has the video loaded. The server starts everyone once all are ready.
 * It has to wait until the video is really at `target`: the server answers a "ready" from anywhere else with another seek, and the two would go back and forth many times a second.
 */
async function sendReady(target: number) {
  const mine = turn
  for (let i = 0; i < 300; i++) {
    if (!isActive.value || mine !== turn) return
    if (!playback.isBuffering.value && (Math.abs(playback.now() - target) < 0.3 || i > 100)) break
    await wait(100)
  }
  if (mine !== turn) return
  waitsForReady = false
  if (currentEntry()) await send('Ready', stateOf(false))
}

function watchBuffering() {
  clearInterval(watcher)
  let hasReported = false, since = 0
  watcher = window.setInterval(() => {
    if (!playback.isVideo.value || waitsForReady || isAway.value || !currentEntry()) { since = 0; return }
    if (playback.isBuffering.value) {
      since ||= Date.now()
      if (!hasReported && Date.now() - since > 1500) { hasReported = true; send('Buffering', stateOf(true)) }
    } else {
      since = 0
      if (hasReported) { hasReported = false; send('Ready', stateOf(true)) }
    }
  }, 250)
}

/** Measures how far this device's clock is from the server's. */
function startClock() {
  clearTimeout(clock)
  let samples: { delay: number; offset: number }[] = [], count = 0
  const measure = async () => {
    const sentAt = Date.now(), answer = await client.value?.get<{ RequestReceptionTime: string; ResponseTransmissionTime: string }>('/GetUtcTime').catch(() => null), back = Date.now()
    if (!isActive.value) return
    const received = date(answer?.RequestReceptionTime)?.getTime(), replied = date(answer?.ResponseTransmissionTime)?.getTime()
    if (received && replied) {
      samples = [...samples, { delay: back - sentAt - (replied - received), offset: (received - sentAt + replied - back) / 2 }].slice(-8)
      const best = samples.reduce((a, b) => (b.delay < a.delay ? b : a))
      offset = best.offset
      send('Ping', { Ping: Math.max(0, Math.round(best.delay / 2)) })
    }
    clock = window.setTimeout(measure, ++count < 4 ? 1000 : 30_000)
  }
  measure()
}

export const sync = {
  groupName, participants, groups, isWaiting, isActive, isShared, isAway, canRejoin,
  create, join, leave, lookUp, reconnect, stepAway, rejoin, reset, handle, setQueue,
  requestPlay: () => request('Unpause', undefined, playback.applyPlay), requestPause: () => request('Pause', undefined, playback.applyPause),
  requestSeek: (time: number) => request('Seek', { PositionTicks: Math.round(time * TICKS) }, () => playback.applySeek(time)),
  requestItem: (at: number) => { const entry = playlist[at]; if (entry) send('SetPlaylistItem', { PlaylistItemId: entry }) },
  // Changes to the list go to everyone, and come back from the server like anyone else's.
  requestMore: (ids: string[], isNext: boolean) => { send('Queue', { ItemIds: ids, Mode: isNext ? 'QueueNext' : 'Queue' }) },
  requestRemoval: (places: number[]) => { const ids = places.flatMap((at) => playlist[at] ?? []); if (ids.length) send('RemoveFromPlaylist', { PlaylistItemIds: ids, ClearPlaylist: false, ClearPlayingItem: false }) },
  requestMove: (from: number, to: number) => { const entry = playlist[from]; if (entry) send('MovePlaylistItem', { PlaylistItemId: entry, NewIndex: to }) },
  requestRepeat: (mode: string) => { send('SetRepeatMode', { Mode: mode }) }, requestShuffle: (isOn: boolean) => { send('SetShuffleMode', { Mode: isOn ? 'Shuffle' : 'Sorted' }) },
  requestNext: () => { if (currentEntry()) send('NextItem', { PlaylistItemId: currentEntry() }) }, requestPrevious: () => { if (currentEntry()) send('PreviousItem', { PlaylistItemId: currentEntry() }) },
}
