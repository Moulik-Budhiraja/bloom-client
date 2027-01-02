// Where someone is. Every page has an address after the #, so the browser's own Back and Forward, reloading and links all work.
import { batch, computed, signal } from '@preact/signals'
import { categoryHash, parseCategory, type Category } from './categories'
import { requestId } from '../api/listing'
import type { Item } from '../api/types'
import { isWrappedSeason } from '../wrapped/season.js'
import { session } from './storage'

export type Route =
  | { page: 'home' | 'favorites' | 'wrapped' | 'playing' | 'elsewhere' | 'downloads' | 'taste' | 'transfers' }
  | { page: 'search'; focus?: true }
  | { page: 'settings'; account?: true }
  | { page: 'category'; category: Category }
  | { page: 'request'; id: string }
  | { page: 'library' | 'livetv' | 'title' | 'collection' | 'album' | 'artist' | 'person'; id: string }
  | { page: 'genre'; id: string; library?: string }

const PLAIN = ['home', 'search', 'favorites', 'settings', 'wrapped', 'playing', 'elsewhere', 'downloads', 'taste', 'transfers'] as const
const WITH_ID = ['library', 'livetv', 'title', 'collection', 'album', 'artist', 'person'] as const

export function hashOf(route: Route): string {
  if (route.page === 'settings' && route.account) return '#/settings/account'
  if (route.page === 'category') return categoryHash(route.category)
  if (route.page === 'home') return '#/'
  if (route.page === 'genre') return `#/genre/${route.id}${route.library ? `?in=${route.library}` : ''}`
  return 'id' in route ? `#/${route.page}/${route.id}` : `#/${route.page}`
}

export function parse(hash: string): Route {
  const [path, query] = hash.replace(/^#\/?/, '').split('?'), [page, id] = path.split('/')
  const known = /^[0-9a-f-]{8,}$/i.test(id ?? '') ? id.replaceAll('-', '') : ''
  if (page === 'settings' && id === 'account') return { page, account: true }
  if (page === 'request' && /^(movie|tv|person)-[1-9]\d{0,14}$/.test(id)) return { page, id }
  if (page === 'category') {
    const category = parseCategory(hash)
    if (category) return { page, category }
  }
  if (page === 'wrapped' && !isWrappedSeason()) return { page: 'home' }
  if ((PLAIN as readonly string[]).includes(page)) return { page } as Route
  if (known && (WITH_ID as readonly string[]).includes(page)) return { page, id: known } as Route
  if (known && page === 'genre') return { page, id: known, library: new URLSearchParams(query).get('in') ?? undefined }
  // An address from Jellyfin's own pages, such as one in a message.
  if (page === 'details') { const from = new URLSearchParams(query).get('id'); if (from) return { page: 'title', id: from.replaceAll('-', '') } }
  return { page: 'home' }
}

export const same = (a: Route, b: Route) => hashOf(a) === hashOf(b)

export interface Page { key: number; at: number; route: Route }
interface Entry { bloom: true; at: number; layer: number; /** The page's own, so that one that has to be made again finds what was kept about it. */ key?: number; /** Goes up when someone else signs in. */ era?: number }

let count = 0, era = 0
const make = (route: Route, at: number, key = count + 1): Page => { count = Math.max(count, key); return { key, at, route } }
const entryFor = ({ at, key }: Page, layer = 0): Entry => ({ bloom: true, at, layer, key, era })

/** The pages that are kept alive: the one in front, and those that Back goes to, just as they were left. */
export const pages = signal<Page[]>([make({ page: 'home' }, 0)])
const at = signal(0)
export const page = computed(() => pages.value.find((one) => one.at === at.value) ?? pages.value[pages.value.length - 1])
export const route = computed(() => page.value.route)
/** Goes up when the place that's already open is chosen again. */
export const topRequests = signal(0)
/** What the page in front is called, for the browser's tab and its history. */
export const pageTitle = signal('')

const KEPT = 6
/** What's remembered about pages, for when Back makes one again: how far it had scrolled, and what was chosen or typed on it. */
export interface Memory { top?: number; tab?: string; words?: string }
const memories = new Map<number, Memory>()
export const memoryOf = (key: number): Memory => memories.get(key) ?? {}
export function remember(key: number, part: Memory) {
  const all = { ...memories.get(key), ...part }
  memories.delete(key)
  memories.set(key, all)
  if (memories.size > 80) memories.delete(memories.keys().next().value!)
}
/** Things that lie over the pages, such as the player. Back closes them first. */
let layers: { name: string; close: () => void }[] = []
let waiting: (() => void)[] = []
let hooks = { turned: () => {} }
/** What has to be tidied up whenever another page comes to the front. */
export const onTurn = (turned: () => void) => { hooks = { turned } }

const state = (): Entry | null => (history.state?.bloom ? history.state : null)

function show(next: Page) {
  batch(() => {
    pages.value = [...pages.value.filter((one) => one.at < next.at && one.at > next.at - KEPT), next]
    at.value = next.at
  })
  hooks.turned()
}

export function startRouter() {
  history.scrollRestoration = 'manual'
  const entry = state()
  era = entry?.era ?? 0
  // An address that was only just asked for is for whoever comes in, and not one of the last person's pages.
  if (!entry) session.remove('bloom.pages')
  const route = parse(location.hash), first = make(route, entry?.at ?? 0, entry?.key), layer = entry?.layer ?? 0
  history.replaceState(entryFor(first, layer), '', hashOf(route))
  pages.value = [first]
  at.value = first.at
  addEventListener('popstate', arrive)
  // What lay over the page is gone after a reload, and Back shouldn't stop at it.
  if (layer) { waiting.push(() => {}); history.go(-layer) }
}

function arrive() {
  const entry = state()
  if (!entry) {
    // Someone typed an address or followed a link, which made an entry of its own.
    closeLayers(0)
    const route = parse(location.hash), next = make(route, at.value + 1)
    history.replaceState(entryFor(next), '', hashOf(route))
    return show(next)
  }
  if (entry.at !== at.value && (entry.era ?? 0) !== era) {
    // The pages of whoever was here before aren't for this person, and neither is what was typed on them.
    closeLayers(0)
    const made = make({ page: 'home' }, entry.at)
    history.replaceState(entryFor(made), '', '#/')
    return show(made)
  }
  closeLayers(entry.layer)
  if (entry.at !== at.value) {
    const there = pages.value.find((one) => one.at === entry.at), next = parse(location.hash)
    // An old Wrapped address can now lead home.
    if (next.page === 'home' && location.hash !== '#/') history.replaceState(entry, '', '#/')
    if (there && same(there.route, next)) { batch(() => { pages.value = pages.value.filter((one) => one.at <= entry.at); at.value = entry.at }); hooks.turned() } else show(make(next, entry.at, entry.key))
  }
  // Forward leads to a film or a picture that was closed, which isn't there to go to anymore.
  if (entry.layer > layers.length) return history.go(layers.length - entry.layer)
  const done = waiting
  waiting = []
  for (const go of done) go()
}

/** `like` is a page that was left earlier, which the new one takes up again. */
export function open(next: Route, like?: number) {
  if (same(route.value, next)) { topRequests.value++; return }
  leaveLayers().then(() => {
    const made = make(next, at.value + 1)
    if (like != null) remember(made.key, memoryOf(like))
    history.pushState(entryFor(made), '', hashOf(next))
    show(made)
  })
}

export const canGoBack = computed(() => at.value > 0)
export function back() {
  if (at.value > 0 || layers.length) return history.back()
  // Opened from a link, so there's nothing before it.
  replace({ page: 'home' })
}

/** Puts another page in the place of this one, which Back then skips. */
export function replace(next: Route) {
  const made = make(next, at.value)
  history.replaceState(entryFor(made), '', hashOf(next))
  show(made)
}

/** After changing accounts nothing of the last one's pages is left. */
export function restart(next: Route = { page: 'home' }) {
  era++
  memories.clear()
  const depth = layers.length, made = make(next, at.value), write = () => history.replaceState(entryFor(made), '', hashOf(next))
  closeLayers(0)
  known.clear()
  batch(() => { pages.value = []; show(made) })
  // Right after a reload the browser may still be on its way back from what lay over the page.
  if (!depth && !waiting.length) return write()
  waiting.push(write)
  if (depth) history.go(-depth)
}

// MARK: Layers

export function addLayer(name: string, close: () => void) {
  layers.push({ name, close })
  history.pushState(entryFor(page.value, layers.length), '', location.hash || '#/')
}
/** Takes a layer's entry out of the history once it has been closed on the page. */
export function dropLayer(name: string) {
  if (layers.at(-1)?.name === name) history.back()
}
/** Runs once nothing lies over the page anymore. */
export function uncovered(run: () => void) { if (layers.length) waiting.push(run); else run() }
function closeLayers(to: number) { while (layers.length > to) layers.pop()!.close() }

/** Closes what lies over the page, and waits until the browser has gone back from it. */
export function leaveLayers(): Promise<void> {
  if (!layers.length) return Promise.resolve()
  const depth = layers.length
  return new Promise((resolve) => { waiting.push(resolve); history.go(-depth) })
}

// MARK: Items

/** What lists already told about an item, for its page to start with. */
const known = new Map<string, Item>()
export function note(item: Item) {
  known.delete(item.Id)
  known.set(item.Id, item)
  if (known.size > 500) known.delete(known.keys().next().value!)
}
export const lookUp = (id: string): Item | undefined => known.get(id)

const FOLDERS = new Set(['CollectionFolder', 'UserView', 'Folder', 'PhotoAlbum', 'AggregateFolder', 'ManualPlaylistsFolder'])
/** The page about an item. Those that have none are played or shown instead. */
export function routeOf(item: Item): Route | null {
  if (item.Type === 'Taste') return null
  if (item.Seerr && requestId(item)) return { page: 'request', id: requestId(item) }
  switch (item.Type) {
    case 'MusicAlbum': case 'Playlist': return { page: 'album', id: item.Id }
    case 'MusicArtist': return { page: 'artist', id: item.Id }
    case 'Person': return { page: 'person', id: item.Id }
    case 'Studio': case 'Genre': case 'MusicGenre': return { page: 'genre', id: item.Id }
    case 'BoxSet': return { page: 'collection', id: item.Id }
    case 'TvChannel': case 'LiveTvChannel': case 'Audio': case 'Photo': return null
    default:
  }
  if (FOLDERS.has(item.Type ?? '')) return { page: item.CollectionType === 'livetv' ? 'livetv' : 'library', id: item.Id }
  return { page: 'title', id: item.Id }
}
