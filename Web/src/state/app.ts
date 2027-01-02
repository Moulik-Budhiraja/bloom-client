// What the whole app knows and does: libraries, what's been watched, messages at the foot of the window, and what can be done to an item.
import { batch, computed, effect, signal, untracked } from '@preact/signals'
import { Client, ServerError } from '../api/client'
import { isAudio, isBook, isChannel, isLookedAt, isMissing, isPhoto, isPlayableFolder, isVideo, progress, resumeKey, title, versionNames } from '../api/item'
import { Socket, type Message } from '../api/socket'
import { TICKS, type Item, type User, type UserData } from '../api/types'
import { offerExternal } from '../player/external'
import { enlarged } from './enlarged'
import { canSave, downloadFor, pauseDownload, removeDownload, saveOffline } from './downloads'
import { connectSeerr, markFor } from './seerr'
import { followRequests, requestActions } from './request-actions'
import { dismiss, invalidateTaste, isDismissed, refreshTaste } from './taste'
import { controls } from '../player/controls'
import { contents, sent } from '../player/queue'
import { playback } from '../player/playback'
import { NEAR, sync } from '../player/syncplay'
import { accountKey, beforeSignOut, refreshAddress, client, current, expire, openDashboard, returnToLast, showSignIn, update } from './accounts'
import { devices } from './devices'
import { refreshSettings, settings } from './preferences'
import type { PagedItems } from './paged'
import { returns, revision, store } from './pages'
import * as remembered from './remembered'
import { sameId } from './remote'
import { showsMissing } from './requests'
import { addLayer, back, dropLayer, leaveLayers, note, onTurn, open as openRoute, pageTitle, restart, routeOf, route, uncovered, type Route } from './router'
import { disk, session } from './storage'

export const libraries = signal<Item[]>([])
export const playlists = signal<Item[]>([])
export const collections = signal<Item[]>([])
export const user = signal<User | null>(null)
export const isAdmin = computed(() => (user.value ? user.value.Policy?.IsAdministrator : current.value?.isAdmin) === true)
export const canDownload = computed(() => user.value?.Policy?.EnableContentDownloading !== false)
export const canEditCollections = computed(() => isAdmin.value || user.value?.Policy?.EnableCollectionManagement === true)
const isOffline = signal(false)
/** The server has said which libraries there are, or that it can't. */
export const knowsLibraries = signal(false)

const hiddenKey = (library: Item) => `${accountKey(current.value)}/${library.Id}`
export const isLibraryHidden = (library: Item) => settings.value.hiddenLibraries.includes(hiddenKey(library))
export const hiddenLibraries = (library: Item, isHidden: boolean) => [...settings.value.hiddenLibraries.filter((one) => one !== hiddenKey(library)), ...(isHidden ? [hiddenKey(library)] : [])]
export const visibleLibraries = computed(() => libraries.value.filter((one) => !isLibraryHidden(one)))
/** The library that's about to be shown with its newest first. */
export const newestFirst = signal<string | null>(null)

// MARK: Messages

export interface Answer { title: string; run: () => void }
export interface Notice { id: number; text: string; answers: Answer[]; placeholder?: string; isSecret?: boolean; canBeEmpty?: boolean; submit?: (text: string) => void }
export const notice = signal<Notice | null>(null)
let notices = 0, noticeTimer = 0

function present(made: Omit<Notice, 'id'>) {
  clearTimeout(noticeTimer)
  notice.value = { ...made, id: ++notices }
}
/** Says something at the foot of the window. A question waits for its answer, unless it has a time of its own. */
export function show(text: string, answers: Answer[] = [], seconds = answers.length ? 0 : 3.2) {
  present({ text, answers })
  if (seconds) noticeTimer = window.setTimeout(dismissNotice, seconds * 1000)
}
export const ask = (text: string, placeholder: string, submit: (text: string) => void, isSecret = false, canBeEmpty = false) => present({ text, answers: [], placeholder, submit, isSecret, canBeEmpty })
export function dismissNotice() { clearTimeout(noticeTimer); notice.value = null }

// MARK: Moving around

export const place = (library: Item): Route => ({ page: library.CollectionType === 'livetv' ? 'livetv' : 'library', id: library.Id })

/** Whether the bar has a place of its own for a page. */
const isPlace = (one: Route) => one.page === 'home' || one.page === 'favorites' || one.page === 'livetv' || (one.page === 'library' && libraries.value.some((library) => library.Id === one.id))

/** What was found by searching has no place in the bar. Everything else belongs to the place it was opened from. */
export function placeOf(routes: Route[]): Route | null {
  for (const one of [...routes].reverse()) { if (one.page === 'search') return one; if (isPlace(one)) return one }
  return null
}
export const showsBack = computed(() => !isPlace(route.value) && route.value.page !== 'search')
/** Pages that are about one thing hide the bar and leave the art alone. */
export const isImmersive = computed(() => route.value.page === 'title' || (route.value.page === 'request' && !route.value.id.startsWith('person-')) || route.value.page === 'playing' || route.value.page === 'elsewhere')

/** `like` is a page that was left earlier, to go on there. */
export function go(to: Route, like?: number) {
  selection.value = []
  if (to.page === 'library' || to.page === 'livetv') if (libraries.value.some((one) => one.Id === to.id) && current.value) rememberLibrary(to.id)
  openRoute(to, like)
}
function rememberLibrary(id: string) {
  const key = accountKey(current.value)
  import('./preferences').then(({ change }) => { if (key === accountKey(current.value)) change({ lastLibrary: { ...settings.value.lastLibrary, [key]: id } }) })
}

/** Opens the page about an item, or plays what has none. */
export async function open(item: Item) {
  note(item)
  if (isPhoto(item)) return showPhoto([item], item)
  if (item.Type === 'Season' && item.SeriesId) { chosenSeason.value = item.Id; return go({ page: 'title', id: item.SeriesId }) }
  const to = routeOf(item)
  if (to) go(to); else play(item)
}
/** The season a show's page opens at, when one was asked for. */
export const chosenSeason = signal<string | null>(null)
export function openId(id: string | undefined, type: string, name?: string) { if (id) open({ Id: id, Type: type, Name: name }) }

// MARK: What lies over the pages

export interface PhotoShow { items: Item[]; index: number }
export const photo = signal<PhotoShow | null>(null)
export const book = signal<Item | null>(null)
/** A trailer that lives on the web. */
export const trailer = signal<string | null>(null)
export const isCovered = computed(() => !!enlarged.value || playback.showsPlayer.value || !!photo.value || !!book.value || !!trailer.value || route.value.page === 'wrapped')

/** Shows a photo among others. The rest of a long list comes in around it once it's there. */
export function showPhoto(items: Item[], item: Item, rest?: Promise<Item[]>) {
  const found = items.filter(isPhoto), photos = found.length ? found : [item]
  if (!photo.value) addLayer('photo', () => { photo.value = null })
  photo.value = { items: photos, index: Math.max(0, photos.findIndex((one) => one.Id === item.Id)) }
  rest?.then((all) => {
    const now = photo.value
    if (now?.items !== photos) return
    const every = all.filter(isPhoto), index = every.findIndex((one) => one.Id === now.items[now.index].Id)
    if (index >= 0) photo.value = { items: every, index }
  }, () => {})
}
export function closePhoto() { photo.value = null; dropLayer('photo') }
export function openBook(item: Item) { if (!book.value) addLayer('book', () => { book.value = null }); book.value = item }
export function closeBook() { book.value = null; dropLayer('book') }
export function openTrailer(url: string) { trailer.value = url; addLayer('trailer', () => { trailer.value = null }) }
export function closeTrailer() { trailer.value = null; dropLayer('trailer') }

// The player fills the window, so Back closes it like any page.
let hadPlayer = false
effect(() => {
  const isOn = playback.showsPlayer.value
  if (isOn === hadPlayer) return
  hadPlayer = isOn
  if (isOn) addLayer('player', () => { if (playback.showsPlayer.peek()) playback.stop() }); else dropLayer('player')
})

// MARK: Playing

export interface PlayOptions { from?: number; source?: string; shuffled?: boolean }
/** Goes up with everything that's started, so that what took longer to find doesn't come after it. */
let starts = 0
export function play(item: Item, options: PlayOptions = {}) {
  starts++
  if (isLookedAt(item)) return look([item], item)
  if (devices.target.value) return playThere(item, options)
  // There may be only pictures or books in it.
  if ((item.Type === 'PhotoAlbum' || item.Type === 'BoxSet') && !options.shuffled) return void playFound(client.value ? contents(client.value, item) : undefined)
  if (offerExternal(item, options.source, () => playback.play(item, options))) return
  playback.play(item, options)
}
const look = (items: Item[], chosen: Item) => (isPhoto(chosen) ? showPhoto(items, chosen) : openBook(chosen))
export function playAll(items: Item[], index?: number, shuffled = false) {
  const chosen = items[index ?? 0], list = items.filter((one) => !isLookedAt(one))
  if (!chosen) return
  starts++
  if (!list.length || (index != null && !shuffled && isLookedAt(chosen))) return look(items, chosen)
  const at = Math.max(0, list.indexOf(chosen))
  if (devices.target.value) return devices.send(list, at, 0)
  playback.playList(list, at, { shuffled })
}
/** Plays what the server finds, unless something else was started while it was looking. */
export async function playFound(find: Promise<Item[]> | undefined, nothing = "There's nothing to play here.") {
  const mine = ++starts, owner = client.value
  playback.unlock()
  const found = await find?.catch((problem: Error) => problem)
  if (mine !== starts || owner !== client.value) return
  if (found instanceof Error) show(found.message); else if (found?.length) playAll(found); else show(nothing)
}
/** Plays the songs of a page's list from one of them on. All of them go into the queue, also those that were never scrolled to. */
export async function playFrom(item: Item, list: PagedItems) {
  const mine = ++starts, owner = client.value, isSent = !!devices.target.value || sync.isActive.value
  if (isSent) {
    // They get no more than what's near.
    playback.unlock()
    await list.needNear(item, NEAR.before, NEAR.after)
    if (mine !== starts || owner !== client.value) return
  }
  const songs = list.around(item).filter(isAudio), at = Math.max(0, songs.findIndex((one) => one.Id === item.Id))
  if (isSent || list.isWhole) playAll(songs, at); else playback.playList(songs, at, { rest: list.all().then((all) => all.filter(isAudio)) })
}

// MARK: Watched and favourite

/** States that changed since a list was loaded. */
export const userData = signal<Record<string, UserData>>({})
export const dataOf = (item: Item): UserData | undefined => userData.value[item.Id] ?? item.UserData
export const isPlayed = (item: Item) => dataOf(item)?.Played === true
export const isFavorite = (item: Item) => dataOf(item)?.IsFavorite === true
export const progressOf = (item: Item) => progress(item, dataOf(item))
const setData = (item: Item, data: UserData | undefined) => {
  const all = { ...userData.value }
  if (data) all[item.Id] = data; else delete all[item.Id]
  userData.value = all
}
const notSaved = () => show("The server didn't save that.")
/** Whether the person who began something is still here once it's done. */
const isStill = (owner: Client | null) => owner?.accountKey === client.value?.accountKey

export async function setPlayed(played: boolean, item: Item) {
  const before = dataOf(item), owner = client.value
  setData(item, { ...before, Played: played, PlaybackPositionTicks: 0, PlayedPercentage: undefined, UnplayedItemCount: played ? 0 : before?.UnplayedItemCount })
  try { await owner?.setPlayed(played, item.Id); libraryChanged() } catch { if (isStill(owner)) { setData(item, before); notSaved() } }
}
export async function setFavorite(favorite: boolean, item: Item) {
  const before = dataOf(item), owner = client.value
  setData(item, { ...before, IsFavorite: favorite })
  try { await owner?.setFavorite(favorite, item.Id); invalidateTaste(); store.expire() } catch { if (isStill(owner)) { setData(item, before); notSaved() } }
}

// MARK: Taking things out of the rows on the home page

export type HomeRow = 'Continue watching' | 'Next up' | 'Continue listening'
/** What was just taken out of a row, until the server's list goes without it. */
const withdrawn = signal<{ item: string; row: HomeRow }[]>([])
export const isShown = (item: Item, row: HomeRow) => !withdrawn.value.some((one) => one.item === item.Id && one.row === row) && !(row === 'Next up' && remembered.isHidden(item))
/** The home page has a new list, so there's no need to leave out what it doesn't have. */
export function settle(row: HomeRow, items: Item[]) {
  const left = withdrawn.peek().filter((one) => one.row !== row || items.some((item) => item.Id === one.item))
  if (left.length !== withdrawn.peek().length) withdrawn.value = left
}
export const withdrawing = (item: Item, row: HomeRow): Action[] => [{ title: `Remove from ${row}`, run: () => withdraw(item, row) }]

function withdraw(item: Item, row: HomeRow) {
  // What's left of a half-watched episode would only move over to the row below.
  const hides = row === 'Next up' || item.Type === 'Episode', before = dataOf(item), owner = client.value
  const clears = row !== 'Next up'
  if (clears) { withdrawn.value = [...withdrawn.value, { item: item.Id, row }]; setData(item, { ...before, PlaybackPositionTicks: 0, PlayedPercentage: undefined }) }
  // What's hidden needs nothing more, and comes back by itself when its show is watched.
  if (hides) remembered.hide(item)
  const restore = () => {
    withdrawn.value = withdrawn.value.filter((one) => one.item !== item.Id || one.row !== row)
    if (clears) setData(item, before)
    if (hides) remembered.unhide(item)
  }
  async function clearPositions(from: Client) {
    const positions = new Map([[item.Id, before?.PlaybackPositionTicks ?? item.UserData?.PlaybackPositionTicks ?? 0]])
    if (from.legacy && row === 'Continue watching') {
      const copies = await from.resume('Video', 100).catch(() => [])
      for (const copy of copies) {
        if (resumeKey(copy) !== resumeKey(item) || !copy.UserData?.PlaybackPositionTicks) continue
        if (copy.Id !== item.Id) {
          if (item.Type !== 'Episode' && !item.Name) continue
          if (Object.entries(item.ProviderIds ?? {}).some(([name, id]) => copy.ProviderIds?.[name] && copy.ProviderIds[name] !== id)) continue
        }
        if (copy.Id !== item.Id || !positions.get(item.Id)) positions.set(copy.Id, copy.UserData.PlaybackPositionTicks)
      }
    }
    const cleared = new Map<string, number>()
    try {
      for (const [id, ticks] of positions) { await from.setPosition(0, id); cleared.set(id, ticks) }
      if (isStill(from)) libraryChanged()
      return cleared
    } catch {
      await Promise.allSettled([...cleared].map(([id, ticks]) => from.setPosition(ticks, id)))
      if (isStill(from)) { restore(); notSaved() }
      return null
    }
  }
  const clearing = clears && owner ? clearPositions(owner) : null
  show(`Removed from ${row}`, [{
    title: 'Undo', run: async () => {
      if (isStill(owner)) restore()
      const positions = await clearing
      if (!owner || !positions) return
      const results = await Promise.allSettled([...positions].map(([id, ticks]) => owner.setPosition(ticks, id)))
      if (!isStill(owner)) return
      libraryChanged()
      if (results.some((one) => one.status === 'rejected')) notSaved()
    },
  }], 7)
}

// MARK: Choosing several things at once

export const selection = signal<Item[]>([])
export const toggleSelection = (item: Item) => { selection.value = selection.value.some((one) => one.Id === item.Id) ? selection.value.filter((one) => one.Id !== item.Id) : [...selection.value, item] }

// MARK: What can be done to an item

/** The same list makes the row of options on an item's page and the menu on a right click. */
export interface Action { title: string; run?: () => void; children?: Action[]; isOn?: boolean }

const MARKABLE = (item: Item) => !isAudio(item) && !['MusicAlbum', 'MusicArtist', 'Playlist'].includes(item.Type ?? '')
/** Extras and what's on a channel now have no page of their own. */
const pageName = (item: Item) => ({ Movie: 'movie', Episode: 'episode', Video: item.ExtraType ? null : 'video', MusicVideo: item.ExtraType ? null : 'video' } as Record<string, string | null>)[item.Type ?? ''] ?? null

interface ActionOptions { onPage?: boolean; plays?: boolean; extra?: Action[] }
/** `extra` is what only makes sense where the item is shown. It goes above the longer list of things that are always there. */
export function actionsFor(item: Item, { onPage = false, plays = false, extra = [] }: ActionOptions = {}): Action[] {
  const list: Action[] = [], add = (name: string, run: () => void) => list.push({ title: name, run })
  if (item.Seerr) {
    if (!onPage) add('Details', () => open(item))
    list.push(...requestActions(item, onPage))
    if (markFor(item) === '+' && !isDismissed(item)) add('Not interested', () => dismiss(item))
    return [...list, ...extra]
  }
  const isMedia = isVideo(item) || isAudio(item) || isPlayableFolder(item), hasPlace = (dataOf(item)?.PlaybackPositionTicks ?? 0) > 0
  if (!onPage && (isMedia || isChannel(item) || isBook(item))) add(isBook(item) ? 'Read' : hasPlace ? 'Resume' : 'Play', () => play(item))
  if (isVideo(item) && hasPlace) add('Play from the start', () => play(item, { from: 0 }))
  if (plays && pageName(item)) add(`Go to ${pageName(item)}`, () => open(item))
  if (item.Type === 'Episode' && item.SeriesId) add('Go to show', () => openId(item.SeriesId, 'Series', item.SeriesName))
  if (isPlayableFolder(item) && item.Type !== 'PhotoAlbum') add('Shuffle', () => play(item, { shuffled: true }))
  const sources = item.MediaSources ?? []
  if (sources.length > 1) list.push({ title: 'Versions', children: versionNames(sources).map((name, i) => ({ title: name, run: () => play(item, { source: sources[i].Id }) })) })
  if (isMedia) {
    const queue = async (run: (items: Item[]) => void) => {
      const owner = client.value, all = await inside([item]).catch((problem: Error) => problem)
      if (!isStill(owner)) return
      if (all instanceof Error) return show(all.message)
      const list = all.filter((one) => !isLookedAt(one))
      if (list.length) run(list); else show("There's nothing to play here.")
    }
    if (playback.isActive.value) add('Play next', () => queue(playback.playNext))
    add('Add to queue', () => queue(playback.addToQueue))
  }
  if (['Audio', 'MusicAlbum', 'MusicArtist', 'MusicGenre'].includes(item.Type ?? '') || (item.Type === 'Playlist' && item.MediaType === 'Audio')) {
    add('Instant mix', () => playFound(client.value?.instantMix(item), "There's nothing to mix."))
  }
  if (!onPage && (isMedia || isBook(item)) && MARKABLE(item)) {
    const played = isPlayed(item)
    add(isBook(item) ? (played ? 'Mark as unread' : 'Mark as read') : played ? 'Mark as unwatched' : 'Mark as watched', () => setPlayed(!played, item))
  }
  if (item.Type === 'Series') list.push(...requestActions(item, onPage))
  list.push(...extra)
  if (!onPage) add(isFavorite(item) ? 'Remove from favorites' : 'Add to favorites', () => setFavorite(!isFavorite(item), item))
  if (isMedia && item.Type !== 'Playlist') list.push({ title: 'Add to playlist', children: listChoices([item]) })
  if (canEditCollections.value && ['Movie', 'Series', 'Video', 'MusicAlbum', 'Book'].includes(item.Type ?? '')) list.push({ title: 'Add to collection', children: setChoices([item]) })
  if (item.Type === 'Audio' && item.AlbumId) add('Go to album', () => openId(item.AlbumId, 'MusicAlbum', item.Album))
  const artist = item.AlbumArtists?.[0] ?? item.ArtistItems?.[0]
  if ((item.Type === 'Audio' || item.Type === 'MusicAlbum') && artist) add('Go to artist', () => openId(artist.Id, 'MusicArtist', artist.Name))
  if (canDownload.value && (isMedia || isLookedAt(item)) && !isMissing(item) && item.Type !== 'Playlist') {
    list.push(saveAction(item))
    if (canSave()) add('Download original', () => download([item]))
  }
  if (isVideo(item) || isAudio(item)) add('Copy stream URL', () => copyStream(item))
  if (item.CanDelete) add('Delete', () => confirmDelete([item]))
  return list
}

/** What can be done to everything that's chosen. */
export const selectionActions = computed((): Action[] => {
  const items = selection.value, after = (run: () => void) => () => { run(); selection.value = [] }
  const list: Action[] = [
    { title: 'Play', run: after(() => playInside(items)) },
    { title: 'Mark as watched', run: after(() => items.forEach((item) => setPlayed(true, item))) },
    { title: 'Mark as unwatched', run: after(() => items.forEach((item) => setPlayed(false, item))) },
    { title: 'Add to favorites', run: after(() => items.forEach((item) => setFavorite(true, item))) },
    { title: 'Add to playlist', children: listChoices(items).map((one) => ({ ...one, run: after(one.run!) })) },
  ]
  if (canEditCollections.value) list.push({ title: 'Add to collection', children: setChoices(items).map((one) => ({ ...one, run: after(one.run!) })) })
  if (canDownload.value && items.some((item) => !isMissing(item))) {
    if (canSave()) {
      const save = items.length === 1 ? saveAction(items[0]) : { title: 'Save offline', run: () => download(items, true) }
      list.push({ title: save.title, run: after(save.run) })
    }
    list.push({ title: canSave() ? 'Download original' : 'Download', run: after(() => download(items)) })
  }
  if (isAdmin.value) list.push({ title: 'Delete', run: () => confirmDelete(items) })
  return list
})

const listChoices = (items: Item[]): Action[] => [...playlists.value.map((list) => ({ title: title(list), run: () => addTo(list, items) })), { title: 'New playlist…', run: () => newPlaylist(items) }]
const setChoices = (items: Item[]): Action[] => [...collections.value.map((set) => ({ title: title(set), run: () => addTo(set, items) })), { title: 'New collection…', run: () => newCollection(items) }]

/** The items themselves, or what's in them. Something that can't be found is left out, unless there's nothing else. */
async function inside(items: Item[]): Promise<Item[]> {
  const owner = client.value
  if (!owner) return []
  const found = await Promise.allSettled(items.map((item) => (item.IsFolder || isPlayableFolder(item) ? contents(owner, item) : [item])))
  const all = found.flatMap((one) => (one.status === 'fulfilled' ? one.value : [])), lost = found.find((one) => one.status === 'rejected')
  if (!all.length && lost) throw lost.reason
  return all
}

/** Plays several things one after the other, with everything in each. */
const playInside = (items: Item[]) => playFound(inside(items))

async function addTo(list: Item, items: Item[]) {
  const ids = items.map((item) => item.Id)
  try {
    await (list.Type === 'BoxSet' ? client.value?.addToCollection(list.Id, ids) : client.value?.addToPlaylist(list.Id, ids))
    show(`Added to ${title(list)}`)
    libraryChanged()
  } catch { show(`That couldn't be added to ${title(list)}.`) }
}
function newPlaylist(items: Item[]) {
  ask('New playlist', 'Name', async (name) => {
    try {
      await client.value?.createPlaylist(name, items.map((item) => item.Id), items[0] && (isAudio(items[0]) || items[0].Type === 'MusicAlbum') ? 'Audio' : 'Video')
      show(`Created ${name}`)
      libraryChanged()
    } catch { show("The playlist couldn't be created.") }
  })
}
function newCollection(items: Item[]) {
  ask('New collection', 'Name', async (name) => {
    try { await client.value?.createCollection(name, items.map((item) => item.Id)); show(`Created ${name}`); libraryChanged() } catch { show("The collection couldn't be created.") }
  })
}
export function confirmDelete(items: Item[]) {
  show(`Delete ${items.length === 1 ? title(items[0]) : `${items.length} items`} and its files from the server?`.replace('items and its', 'items and their'), [
    {
      title: 'Delete', run: async () => {
        const done = await Promise.allSettled(items.map((item) => client.value!.delete(item.Id))), failed = done.filter((one) => one.status === 'rejected').length
        selection.value = []
        const now = route.value
        if ('id' in now && !failed && items.some((item) => item.Id === now.id)) back()
        libraryChanged()
        show(failed ? `The server didn't delete ${failed === items.length ? 'that' : `${failed} of them`}.` : 'Deleted')
      },
    },
    { title: 'Keep', run: dismissNotice },
  ])
}

async function copyStream(item: Item) {
  try { await navigator.clipboard.writeText(client.value!.streamUrl(item, isAudio(item))); show('Copied') } catch { show("Your browser didn't let Bloom copy that.") }
}

export function saveAction(item: Item): Answer {
  const entry = downloadFor(item)
  if (entry?.complete) return { title: 'Remove download', run: () => show(`Remove the download of ${title(item)}?`, [
    { title: 'Remove', run: () => removeDownload(entry).catch((error) => show(error.message)) },
    { title: 'Keep', run: dismissNotice },
  ]) }
  if (entry?.paused || entry?.error) return { title: 'Resume download', run: () => pauseDownload(entry, false).catch((error) => show(error.message)) }
  if (entry) return { title: 'Manage download', run: () => go({ page: 'downloads' }) }
  const offline = canSave()
  return { title: offline ? 'Save offline' : 'Download', run: () => download([item], offline) }
}

export async function download(items: Item[], offline = false) {
  const owner = client.value
  if (!owner) return
  const found = await inside(items).catch((problem: Error) => problem)
  if (!isStill(owner)) return
  if (found instanceof Error) return show(found.message)
  const all = found.filter((item) => item.LocationType !== 'Virtual')
  if (!all.length) return show("There's nothing to download.")
  if (offline) {
    try { await saveOffline(all, owner) } catch (error) { if (isStill(owner)) show((error as Error).message) }
    return
  }
  const start = async () => {
    show(all.length === 1 ? `Downloading ${title(all[0])}` : `Downloading ${all.length} files`)
    for (const item of all) {
      if (client.value !== owner) break
      const link = document.createElement('a')
      link.href = owner.downloadUrl(item.Id)
      link.download = ''
      document.body.append(link)
      link.click()
      link.remove()
      // Browsers drop all but the last of several that are asked for at once.
      await new Promise((resolve) => setTimeout(resolve, 700))
    }
  }
  if (all.length < 4) start(); else show(`Download ${all.length} files?`, [{ title: 'Download', run: start }, { title: 'Cancel', run: dismissNotice }])
}

// MARK: Accounts

/** The sign-in page lies over the others, so Back returns to whoever was here. */
export function addAccount() {
  addLayer('sign-in', () => { if (!client.value) returnToLast() })
  showSignIn()
}
/** The page goes out of the history once the account is open. */
export const leaveSignIn = returnToLast

// MARK: Other screens and speakers

export { devices }
/** Plays something on the device that was chosen. */
async function playThere(item: Item, { from, shuffled }: PlayOptions) {
  const mine = starts, { build } = await import('../player/queue')
  const made = await build(client.value!, item, shuffled).catch((problem: Error) => problem)
  if (mine !== starts) return
  if (made instanceof Error) show(made.message); else if (!made.items.length) show("There's nothing to play here."); else devices.send(made.items, made.start, from != null ? from * TICKS : dataOf(made.items[made.start])?.PlaybackPositionTicks ?? 0)
}

// MARK: Keeping up with the server

let socket: Socket | null = null, reload = 0

/** Reloads open pages soon. Changes arrive in bursts, so this waits for a quiet moment. */
export function libraryChanged() {
  clearTimeout(reload)
  reload = window.setTimeout(() => {
    invalidateTaste()
    store.expire()
    revision.value++
    refreshData()
    loadLibraries()
    loadLists()
    if (!user.value) loadUser()
  }, 400)
}
let hasMissed = false
/** Whether a show has been watched depends on its episodes. The server tells when one of those changes, but not what that makes of the show. After a gap it can be anything that changed. */
async function refreshData() {
  const owner = client.value, isAll = hasMissed, before = userData.value, ids = Object.keys(before).filter((id) => isAll || before[id].UnplayedItemCount != null)
  hasMissed = false
  if (!owner || !ids.length) return
  const found = await owner.byId(ids).catch(() => null)
  if (client.value !== owner) return
  if (!found) { hasMissed ||= isAll; return }
  const all = { ...userData.value }
  for (const id of ids) {
    // What was changed here in the meantime is newer.
    if (all[id] !== before[id]) continue
    const fresh = found.get(id)?.UserData
    if (fresh) all[id] = fresh; else if (isAll) delete all[id]
  }
  userData.value = all
}
/** The connection was gone for a while, or this browser was. What's on the screen is from before, and what changed in the meantime was never heard of. */
function catchUp() { hasMissed = true; returns.value++; refreshTaste(); connectSeerr(); libraryChanged(); remembered.refresh(); refreshSettings(); playback.locate() }

/** `saved` is done once those from last time are in. */
async function loadLibraries(saved?: Promise<void>) {
  const owner = client.value, account = current.value
  if (!owner || !account) return
  try {
    const views = await owner.views()
    if (client.value !== owner) return
    isOffline.value = false
    knowsLibraries.value = true
    if (JSON.stringify(views) !== JSON.stringify(libraries.value)) libraries.value = views
    disk.write(`${accountKey(account)}/views`, views)
  } catch (error) {
    // Those from last time are still good, and may only just be coming in.
    await saved
    if (client.value !== owner) return
    if (error instanceof ServerError && error.kind === 'unauthorized') {
      if (account.addresses) await refreshAddress()
      if (client.peek() === owner) { show('Your sign-in has expired.'); expire() }
    } else {
      if (!isOffline.value && libraries.value.length) show("Can't reach the server.")
      isOffline.value = true
      knowsLibraries.value = true
    }
  }
}

/** Who's signed in, with what they may do and what they set for all their devices. */
async function loadUser() {
  const owner = client.value, me = await owner?.me().catch(() => null), account = current.value
  if (!me || !account || client.value !== owner) return
  user.value = me
  showsMissing.value = me.Configuration?.DisplayMissingEpisodes === true
  if (me.Name !== account.userName || me.PrimaryImageTag !== account.imageTag || isAdmin.value !== account.isAdmin) update({ isAdmin: isAdmin.value, userName: me.Name ?? account.userName, imageTag: me.PrimaryImageTag })
}

async function loadLists() {
  const owner = client.value
  if (!owner) return
  const list = (includeItemTypes: string) => owner.items({ includeItemTypes, recursive: true, sortBy: 'SortName' }).then((found) => found.Items, () => null)
  const [lists, sets] = await Promise.all([list('Playlist'), list('BoxSet')])
  if (client.value !== owner) return
  batch(() => { if (lists) playlists.value = lists; if (sets) collections.value = sets })
}

let opened: Client | null = null, openedFor: string | null = null
/** Runs whenever someone else is in front, or the same person signed in anew. */
async function connect() {
  const owner = client.value, account = current.value
  if (owner === opened) return
  opened = owner
  connectSeerr()
  refreshTaste()
  socket?.stop()
  socket = null
  const isSame = openedFor !== null && openedFor === accountKey(account)
  if (isSame && owner) { dropLayer('sign-in'); playback.renew() }
  if (!isSame) {
    playback.leave()
    devices.forget()
    store.clear()
    // An Undo or a question from before would be about the wrong person's things. What only says something can stay.
    if (notice.value?.answers.length || notice.value?.submit) dismissNotice()
    batch(() => { libraries.value = []; playlists.value = []; collections.value = []; userData.value = {}; withdrawn.value = []; selection.value = []; user.value = null; isOffline.value = false; knowsLibraries.value = false })
    // The first page may have been asked for by its address. After a reload, those before it can still be someone else's.
    const whose = openedFor ?? session.get('bloom.pages')
    if (account && whose !== null && whose !== accountKey(account)) restart()
    if (account) { openedFor = accountKey(account); session.set('bloom.pages', openedFor) }
  }
  remembered.refresh()
  refreshSettings()
  if (!owner || !account) return
  const saved = isSame ? undefined : disk.read<Item[]>(`${accountKey(account)}/views`).then((saved) => { if (client.value === owner && saved && !knowsLibraries.value) libraries.value = saved })
  const isIn = loadLibraries(saved), isKnown = loadUser()
  await isIn
  if (client.value !== owner) return
  await isKnown
  if (client.value !== owner) return
  if (!owner.token) return
  socket = new Socket(owner)
  // Someone who signed in anew had a connection before, and the server took them out of their group with it.
  let isFirst = !isSame
  socket.onConnect = () => {
    const announced = owner.announce().catch(() => {})
    if (!isFirst) sync.reconnect(announced)
    if (!isFirst || isOffline.value) catchUp()
    devices.follow()
    isFirst = false
  }
  socket.onDisconnect = () => Client.onUnreachable(owner)
  socket.onMessage = handle
  socket.start()
  loadLists()
}

export function startApp() {
  followRequests()
  // What's playing says where it stopped before the sign-in it was opened with ends.
  beforeSignOut(() => playback.leave())
  onTurn(() => { selection.value = []; hasBrightArt.value = false; pageTitle.value = '' })
  playback.onStart = (item) => { remembered.unhide(item); withdrawn.value = withdrawn.value.filter((one) => one.item !== item.Id) }
  playback.onLibraryChange = libraryChanged
  playback.configuration = () => user.peek()?.Configuration
  // The device was removed or the password changed while this was open. Asking for the libraries again finds out for sure.
  let isChecking = false
  Client.onRefused = (refused) => { if (refused !== client.value || isChecking) return; isChecking = true; loadLibraries().finally(() => { isChecking = false }) }
  effect(() => { const text = playback.message.value; if (text) { show(text); playback.message.value = null } })
  // The page about the current song has nothing to show once the music is over or a video took its place.
  const hasNothing = () => !(playback.isActive.value && playback.isAudio.value) && !playback.showsPlayer.value && route.value.page === 'playing'
  effect(() => { if (hasNothing()) queueMicrotask(() => { if (hasNothing()) uncovered(() => { if (hasNothing()) back() }) }) })
  // After a reload the page about another device waits to hear what's on there.
  effect(() => { if (route.value.page === 'elsewhere' && devices.isKnown.value && !devices.shown.value) devices.leavePage() })
  let away = 0
  document.addEventListener('visibilitychange', async () => {
    if (document.hidden) { away = Date.now(); return }
    const owner = client.peek()
    if (current.peek()?.addresses) await refreshAddress()
    if (client.peek() !== owner || document.hidden) return
    if (owner) devices.follow()
    // Time passed, and the connection may have been cut without anyone noticing.
    if (away && Date.now() - away > 60_000) { socket?.check(); catchUp() } else refreshSettings()
  })
  addEventListener('online', async () => {
    const owner = client.peek()
    if (current.peek()?.addresses) await refreshAddress()
    if (client.peek() === owner) { socket?.restart(); catchUp() }
  })
  // At once, or the last person's page would be drawn for the next one before it's gone.
  effect(() => { client.value; untracked(connect) })
}
/** True when the art behind the back arrow is too bright for a light arrow. */
export const hasBrightArt = signal(false)

function handle({ type, data }: Message) {
  switch (type) {
    case 'UserDataChanged': {
      // Another tab can have someone else in it, and to the server both are the same browser.
      if (data?.UserId && data.UserId.replaceAll('-', '') !== client.value?.userId.replaceAll('-', '')) break
      // Also sent when another device starts or stops something.
      devices.look()
      store.expire()
      const all = { ...userData.value }
      for (const one of (data?.UserDataList ?? []) as UserData[]) if (one.ItemId) all[one.ItemId.replaceAll('-', '')] = one
      userData.value = all
      playback.forget((data?.UserDataList ?? []).map((one: UserData) => one.ItemId?.replaceAll('-', '')))
      if (!playback.showsPlayer.value) libraryChanged()
      break
    }
    case 'LibraryChanged': playback.forget(); libraryChanged(); break
    case 'TimerCreated': case 'TimerCancelled': case 'SeriesTimerCreated': case 'SeriesTimerCancelled': libraryChanged(); break
    case 'SyncPlayCommand': case 'SyncPlayGroupUpdate': sync.handle({ type, data }); break
    case 'Play': if (isOurs(data)) startFrom(data); break
    case 'Playstate': if (isOurs(data)) steer(data); break
    // A message from whoever runs the server is for everybody.
    case 'GeneralCommand': if (isOurs(data) || data?.Name === 'DisplayMessage') obey(data?.Name, data?.Arguments ?? {}); break
    default:
  }
}

/** Only this account's own devices have a say in what plays here. The server lets administrators, and anyone it's told to, control everybody's. It leaves the name out when the request came from itself. */
const isOurs = (request?: { ControllingUserId?: string }) => !/[^0-]/.test(request?.ControllingUserId ?? '') || sameId(request!.ControllingUserId, client.value?.userId)

/** Another device sends something to play here. */
export async function startFrom(request: { ItemIds?: string[]; StartPositionTicks?: number; PlayCommand?: string; StartIndex?: number }) {
  const ids = request?.ItemIds ?? []
  if (!ids.length || !client.value) return
  const isAdded = request.PlayCommand === 'PlayNext' || request.PlayCommand === 'PlayLast', mine = isAdded ? starts : ++starts, owner = client.value
  const known = new Map<string, Item>()
  await client.value.byId([...new Set(ids)], known).catch(() => {})
  const items = ids.flatMap((id) => known.get(id) ?? [])
  if (!items.length || owner !== client.value || (!isAdded && mine !== starts)) return
  const playable = items.filter((item) => !isLookedAt(item))
  if (request.PlayCommand === 'PlayNext') return playback.playNext(playable)
  if (request.PlayCommand === 'PlayLast') return playback.addToQueue(playable)
  const chosen = items[Math.min(request.StartIndex ?? 0, items.length - 1)]
  if (isLookedAt(chosen)) return void leaveLayers().then(() => look(items, chosen))
  // A video would begin behind a book that's still open.
  if (photo.value || book.value || trailer.value) await leaveLayers()
  if (mine !== starts) return
  const from = (request.StartPositionTicks ?? 0) / TICKS
  if (playable.length === 1 && (isPlayableFolder(chosen) || isVideo(chosen))) return playback.play(chosen, { from })
  const made = sent(playable, playable.indexOf(chosen))
  playback.playList(made.items, made.start, { from, shuffled: request.PlayCommand === 'PlayShuffle' })
}

function steer(request: { Command?: string; SeekPositionTicks?: number }) {
  controls.steered()
  switch (request?.Command) {
    case 'Stop': return playback.stop()
    case 'Pause': return playback.pause()
    case 'Unpause': return playback.resume()
    case 'PlayPause': return playback.toggle()
    case 'NextTrack': return playback.next()
    case 'PreviousTrack': return playback.previous()
    case 'Seek': return playback.seek((request.SeekPositionTicks ?? 0) / TICKS)
    case 'FastForward': return playback.skip(settings.value.skipForward)
    case 'Rewind': return playback.skip(-settings.value.skipBack)
    default:
  }
}

async function obey(name: string | undefined, values: Record<string, string>) {
  const value = (wanted: string) => Object.entries(values).find(([key]) => key.toLowerCase() === wanted.toLowerCase())?.[1]
  const number = (wanted: string) => { const found = Number(value(wanted)); return value(wanted) == null || isNaN(found) ? null : found }
  switch (name) {
    case 'SetVolume': { const volume = number('Volume'); if (volume != null) playback.setVolume(volume); break }
    case 'VolumeUp': playback.setVolume(settings.value.volume + 5); break
    case 'VolumeDown': playback.setVolume(settings.value.volume - 5); break
    case 'Mute': playback.setMuted(true); break
    case 'Unmute': playback.setMuted(false); break
    case 'ToggleMute': playback.setMuted(!settings.value.muted); break
    case 'SetAudioStreamIndex': { const index = number('Index'); if (index != null) playback.selectAudio(index); break }
    case 'SetSubtitleStreamIndex': { const index = number('Index'); if (index != null) playback.selectSubtitle(index < 0 ? null : index); break }
    case 'SetRepeatMode': { const mode = value('RepeatMode'); if (mode === 'RepeatNone' || mode === 'RepeatAll' || mode === 'RepeatOne') playback.setRepeat(mode); break }
    case 'SetShuffleQueue': case 'SetPlaybackOrder': if (((value('ShuffleMode') ?? value('PlaybackOrder')) === 'Shuffle') !== playback.isShuffled.value) playback.toggleShuffle(); break
    case 'ToggleFullscreen': playback.toggleFullScreen(); break
    case 'DisplayMessage': { const text = value('Text'); if (text) show(text); break }
    case 'DisplayContent': { const id = value('ItemId'), owner = client.value, item = id ? await owner?.item(id).catch(() => null) : null; if (item && isStill(owner)) leaveLayers().then(() => open(item)); break }
    case 'GoHome': go({ page: 'home' }); break
    case 'GoToSearch': go({ page: 'search', focus: true }); break
    default:
  }
}

export { openDashboard }
