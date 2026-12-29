// The other screens and speakers of this account: what they're playing, and the one that things are sent to from here.
import { batch, computed, effect, signal } from '@preact/signals'
import { isAudio } from '../api/item'
import type { Item, RemoteSession } from '../api/types'
import { playback } from '../player/playback'
import { client } from './accounts'
import { show } from './app'
import { nameOf, RemotePlayer } from './remote'
import { back, route, uncovered } from './router'

const available = signal<RemoteSession[]>([])
/** Where anything that's played goes, when that isn't here. */
const target = signal<RemoteSession | null>(null)
/** Everything that's on elsewhere, in the order it was found. */
const playing = signal<RemotePlayer[]>([])
const shownId = signal<string | null>(null)
/** The server has said what's on. */
const isKnown = signal(false)
/** Those that were put away, with when they last played. They come back with whatever they play after a break. */
const hidden = signal<ReadonlyMap<string, number>>(new Map())
/** What was just stopped from here. The server can take a moment to say so too. */
let stopped = new Map<string, { item: string; until: number }>()
/** Where each of them was, and since when the server has been saying that. */
let places = new Map<string, { place: string; since: number }>()
let timer = 0, soon = 0, volumeTimer = 0, lostAt = 0, sentAt = 0, isFollowing = false, isWatched = false, round = 0, leaving: Promise<void> | null = null

/** The one that the page is about. */
const shown = computed(() => playing.value.find((one) => one.id === shownId.value) ?? null)
/** What the bar at the foot of every page is about: the device that was chosen, also when nothing is on, or else one that's playing. */
const bar = computed(() => {
  const chosen = target.value
  if (chosen) return playing.value.find((one) => one.id === chosen.Id) ?? new RemotePlayer(chosen)
  return shown.value && !hidden.value.has(shown.value.id) ? shown.value : null
})
const nextShown = () => { const open = playing.peek().filter((one) => !hidden.peek().has(one.id)); return (open.find((one) => !one.isPaused) ?? open[0])?.id ?? null }
const hide = (id: string, isHidden: boolean) => { const all = new Map(hidden.peek()); if (isHidden) all.set(id, Date.now()); else all.delete(id); hidden.value = all }

/** The page has nothing to show once it's over. Going back takes the browser a moment, and a player that opens before that would be what it closes. */
function leavePage(): Promise<void> {
  if (route.peek().page !== 'elsewhere') return Promise.resolve()
  return leaving ??= new Promise((resolve) => uncovered(() => {
    if (route.peek().page === 'elsewhere') back()
    const done = () => { stop(); clearTimeout(limit); leaving = null; resolve() }
    const limit = setTimeout(done, 1000), stop = effect(() => { if (route.value.page !== 'elsewhere') queueMicrotask(done) })
  }))
}

/** What was shown is over. The page goes on with another device that something is on. */
function moveOn() { shownId.value = nextShown(); if (!shownId.peek()) leavePage() }

/** The server takes minutes to notice that an app is gone, such as on a TV that was switched off. What plays is somewhere else at least every ten seconds. */
function isStill(session: RemoteSession, now: number) {
  const { Id: id, NowPlayingItem: item, PlayState: state } = session, place = `${item?.Id} ${state?.PositionTicks}`, isPlaying = !!item?.RunTimeTicks && !state?.IsPaused, last = places.get(id!)
  const since = isPlaying && last?.place === place ? last.since : now
  places.set(id!, { place: isPlaying ? place : '', since })
  return now - since >= 45_000
}

function take(sessions: RemoteSession[], now = Date.now()) {
  batch(() => {
    available.value = sessions.filter((one) => one.SupportsRemoteControl !== false && one.PlayableMediaTypes?.length)
    const chosen = target.peek()?.Id
    if (chosen) target.value = available.peek().find((one) => one.Id === chosen) ?? target.peek()
    stopped = new Map([...stopped].filter(([, one]) => now < one.until))
    places = new Map([...places].filter(([id]) => sessions.some((one) => one.Id === id)))
    const on = new Map(sessions.filter((one) => one.Id && one.NowPlayingItem && stopped.get(one.Id)?.item !== one.NowPlayingItem.Id && !isStill(one, now)).map((one) => [one.Id!, one]))
    let isWaiting = false
    const kept = playing.peek().filter((player) => {
      const session = on.get(player.id)
      if (session) { player.hear(session, now); on.delete(player.id); return true }
      // Between two episodes, and while a device opens the same one in another way, nothing is on for a moment.
      player.missed ||= now
      return now - player.missed < 5000 && (isWaiting = true)
    })
    playing.value = [...kept, ...[...on.values()].map((one) => new RemotePlayer(one, now))]
    if (hidden.peek().size) hidden.value = new Map([...hidden.peek()].map(([id, last]): [string, number] => [id, playing.peek().some((one) => one.id === id) ? now : last]).filter(([, last]) => now - last <= 60_000))
    if (!shown.peek()) moveOn()
    isKnown.value = true
    if (isWaiting) look(2000)
  })
}

async function refresh() {
  const owner = client.peek(), found = await owner?.sessions().catch(() => null)
  if (!owner || owner !== client.peek()) return
  if (found) { lostAt = 0; take(found) } else if (!lostAt) lostAt = Date.now()
  // A connection that comes right back leaves everything as it was.
  else if (Date.now() - lostAt > 30_000) take([])
}

/** Asks again and again for as long as the page is in sight. The server says when something starts or stops, so with nothing on this is only for what was missed. */
async function follow() {
  const mine = ++round
  isFollowing = true
  clearTimeout(timer)
  if (document.hidden) return
  await refresh()
  if (mine !== round || !isFollowing) return
  // What was just sent there begins any moment.
  timer = window.setTimeout(follow, isWatched || Date.now() - sentAt < 15_000 ? 2000 : target.peek() || playing.peek().length ? 5000 : 30_000)
}
function rest() { round++; isFollowing = false; clearTimeout(timer); clearTimeout(soon) }
/** Something has just changed on one of them. */
function look(ms = 400) { if (!isFollowing) return; clearTimeout(soon); soon = window.setTimeout(() => { if (isFollowing) follow() }, ms) }
/** With the page about it open it's asked for more often. */
function watch(on: boolean) { const isNew = on && !isWatched; isWatched = on; if (isNew) follow() }

// MARK: Choosing

function choose(session: RemoteSession | null) {
  batch(() => { target.value = session; if (session?.Id) { hide(session.Id, false); shownId.value = session.Id } })
  if (session) follow()
}
const pick = (player: RemotePlayer) => batch(() => { hide(player.id, false); shownId.value = player.id })
/** Takes the bar away. What's on there goes on. */
function putAway() {
  batch(() => {
    const id = bar.peek()?.id
    if (id) hide(id, true)
    target.value = null
    if (shownId.peek() && hidden.peek().has(shownId.peek()!)) shownId.value = nextShown()
  })
}
/** Another account has other devices. */
function forget() {
  rest()
  stopped.clear()
  places.clear()
  lostAt = 0
  batch(() => { target.value = null; available.value = []; playing.value = []; shownId.value = null; hidden.value = new Map(); isKnown.value = false })
}

// MARK: Playing there

async function send(items: Item[], index: number, ticks: number) {
  const to = target.peek()
  if (!to?.Id) return
  if (isAudio(items[index]) && to.PlayableMediaTypes && !to.PlayableMediaTypes.includes('Audio')) return show(`${nameOf(to)} can't play music.`)
  try {
    // The list travels in the address, so only what's ahead goes along.
    await client.value!.playOn(to.Id, items.slice(index, index + 100).map((item) => item.Id), ticks)
    show(`Playing on ${nameOf(to)}`)
    sentAt = Date.now()
    look(1500)
  } catch { show(`${nameOf(to)} didn't answer.`) }
}

// MARK: Controlling

const failed = (player: RemotePlayer) => () => show(`${player.deviceName} didn't answer.`)
function tell(player: RemotePlayer, name: string, seconds?: number) { client.peek()?.sendPlaystate(name, player.id, seconds).catch(failed(player)).then(() => look()) }
function command(player: RemotePlayer, name: string, values?: Record<string, string>) { client.peek()?.sendCommand(name, player.id, values).catch(failed(player)) }

function togglePlay(player: RemotePlayer) { player.pause(!player.isPaused); tell(player, player.isPaused ? 'Pause' : 'Unpause') }
function seek(player: RemotePlayer, to: number) { player.seek(to); tell(player, 'Seek', Math.max(0, to)) }
const skip = (player: RemotePlayer, by: number) => seek(player, Math.min(player.position() + by, Math.max(0, player.duration - 1)))
const next = (player: RemotePlayer) => tell(player, 'NextTrack'), previous = (player: RemotePlayer) => tell(player, 'PreviousTrack')
function stop(player: RemotePlayer) { tell(player, 'Stop'); gone(player) }
/** Doesn't wait for the server to say that it's over. */
function gone(player: RemotePlayer) {
  batch(() => {
    if (player.item) stopped.set(player.id, { item: player.item.Id, until: Date.now() + 6000 })
    playing.value = playing.peek().filter((one) => one !== player)
    if (!shown.peek()) moveOn()
  })
}
/** A drag along the line changes it far more often than the other device can follow. */
function setVolume(player: RemotePlayer, to: number) {
  player.setVolume(Math.round(to))
  volumeTimer ||= window.setTimeout(() => { volumeTimer = 0; command(player, 'SetVolume', { Volume: String(player.volume) }) }, 120)
}
function toggleMute(player: RemotePlayer) { player.mute(!player.isMuted); command(player, player.isMuted ? 'Mute' : 'Unmute') }
function pickAudio(player: RemotePlayer, index: number) { player.pickAudio(index); command(player, 'SetAudioStreamIndex', { Index: String(index) }) }
function pickSubtitle(player: RemotePlayer, index: number) { player.pickSubtitle(index); command(player, 'SetSubtitleStreamIndex', { Index: String(index) }) }

let handovers = 0
/** Goes on with it in this browser, from the same place, and stops it over there. */
async function playHere(player: RemotePlayer) {
  const owner = client.peek(), item = player.item, mine = ++handovers
  if (!owner || !item) return
  // The film starts after an answer of the server, when this touch is long forgotten.
  playback.unlock()
  const ids = isAudio(item) ? (player.session.NowPlayingQueue ?? []).map((one) => one.Id) : [], known = new Map<string, Item>()
  if (ids.length <= 1 && playback.readyFor(item).isKnown) {
    const from = player.position()
    if (target.peek()?.Id === player.id) target.value = null
    if (player.canControl) stop(player); else { hide(player.id, true); gone(player) }
    await leavePage()
    if (owner !== client.peek()) return
    playback.play(item, { from })
    return
  }
  if (ids.length > 1) { const around = Math.max(0, ids.indexOf(item.Id) - 20); await owner.byId([...new Set(ids.slice(around, around + 100))], known).catch(() => {}) }
  const list = ids.flatMap((id) => known.get(id) ?? []), at = list.findIndex((one) => one.Id === item.Id), whole = at < 0 ? await owner.item(item.Id).catch(() => null) : null
  if (owner !== client.peek() || mine !== handovers) return
  // It went on to the next one meanwhile, so that's the one to take over.
  if (player.item && player.item.Id !== item.Id) return playHere(player)
  if (at < 0 && !whole) return show("The server didn't answer.")
  const from = player.position()
  if (target.peek()?.Id === player.id) target.value = null
  if (player.canControl) stop(player); else { hide(player.id, true); gone(player) }
  await leavePage()
  if (owner !== client.peek()) return
  if (whole) playback.play(whole, { from }); else playback.playList(list, at, { from })
}

export const devices = {
  available, target, playing, shown, bar, isKnown,
  refresh, take, follow, rest, look, watch, choose, pick, putAway, forget, send,
  togglePlay, seek, skip, next, previous, stop, setVolume, toggleMute, pickAudio, pickSubtitle, playHere, leavePage,
}
