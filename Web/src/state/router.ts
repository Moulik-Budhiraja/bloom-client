// Where someone is. Every page has an address after the #, so the browser's own Back and Forward, reloading and links all work.
import { batch, computed, signal } from '@preact/signals'
import type { Item } from '../api/types'

export type Route =
  | { page: 'home' | 'search' | 'favorites' | 'settings' | 'playing' }
  | { page: 'library' | 'livetv' | 'title' | 'collection' | 'album' | 'artist' | 'person'; id: string }
  | { page: 'genre'; id: string; library?: string }

const PLAIN = ['home', 'search', 'favorites', 'settings', 'playing'] as const
const WITH_ID = ['library', 'livetv', 'title', 'collection', 'album', 'artist', 'person'] as const

export function hashOf(route: Route): string {
  if (route.page === 'home') return '#/'
  if (route.page === 'genre') return `#/genre/${route.id}${route.library ? `?in=${route.library}` : ''}`
  return 'id' in route ? `#/${route.page}/${route.id}` : `#/${route.page}`
}

export function parse(hash: string): Route {
  const [path, query] = hash.replace(/^#\/?/, '').split('?'), [page, id] = path.split('/')
  const known = /^[0-9a-f-]{8,}$/i.test(id ?? '') ? id.replaceAll('-', '') : ''
  if ((PLAIN as readonly string[]).includes(page)) return { page } as Route
  if (known && (WITH_ID as readonly string[]).includes(page)) return { page, id: known } as Route
  if (known && page === 'genre') return { page, id: known, library: new URLSearchParams(query).get('in') ?? undefined }
  // An address from Jellyfin's own pages, such as one in a message.
  if (page === 'details') { const from = new URLSearchParams(query).get('id'); if (from) return { page: 'title', id: from.replaceAll('-', '') } }
  return { page: 'home' }
}

export const same = (a: Route, b: Route) => hashOf(a) === hashOf(b)

export interface Page { key: number; at: number; route: Route; scroll: number }
interface Entry { bloom: true; at: number; layer: number }

let count = 0
const make = (route: Route, at: number): Page => ({ key: ++count, at, route, scroll: 0 })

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
/** Things that lie over the pages, such as the player. Back closes them first. */
let layers: { name: string; close: () => void }[] = []
let waiting: (() => void)[] = []
let hooks = { turned: () => {} }
/** What has to be tidied up whenever another page comes to the front. */
export const onTurn = (turned: () => void) => { hooks = { turned } }

const state = (): Entry | null => (history.state?.bloom ? history.state : null)

function show(route: Route, place: number) {
  batch(() => {
    const kept = pages.value.filter((one) => one.at < place && one.at > place - KEPT)
    pages.value = [...kept, make(route, place)]
    at.value = place
  })
  hooks.turned()
}

export function startRouter() {
  history.scrollRestoration = 'manual'
  const entry = state(), place = entry?.at ?? 0, first = parse(location.hash)
  history.replaceState({ bloom: true, at: place, layer: 0 } satisfies Entry, '', hashOf(first))
  pages.value = [make(first, place)]
  at.value = place
  addEventListener('popstate', arrive)
}

function arrive() {
  const entry = state()
  if (!entry) {
    // Someone typed an address or followed a link, which made an entry of its own.
    closeLayers(0)
    const route = parse(location.hash), place = at.value + 1
    history.replaceState({ bloom: true, at: place, layer: 0 } satisfies Entry, '', hashOf(route))
    return show(route, place)
  }
  closeLayers(entry.layer)
  if (entry.at !== at.value) {
    const there = pages.value.find((one) => one.at === entry.at)
    if (there && same(there.route, parse(location.hash))) { batch(() => { pages.value = pages.value.filter((one) => one.at <= entry.at); at.value = entry.at }); hooks.turned() } else show(parse(location.hash), entry.at)
  }
  const done = waiting
  waiting = []
  for (const go of done) go()
}

export function open(next: Route) {
  if (same(route.value, next)) { topRequests.value++; return }
  leaveLayers().then(() => {
    const place = at.value + 1
    history.pushState({ bloom: true, at: place, layer: 0 } satisfies Entry, '', hashOf(next))
    show(next, place)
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
  history.replaceState({ bloom: true, at: at.value, layer: 0 } satisfies Entry, '', hashOf(next))
  show(next, at.value)
}

/** After changing accounts nothing of the last one's pages is left. */
export function restart(next: Route = { page: 'home' }) {
  closeLayers(0)
  batch(() => { pages.value = []; replace(next) })
}

// MARK: Layers

export function addLayer(name: string, close: () => void) {
  layers.push({ name, close })
  history.pushState({ bloom: true, at: at.value, layer: layers.length } satisfies Entry, '', location.hash || '#/')
}
/** Takes a layer's entry out of the history once it has been closed on the page. */
export function dropLayer(name: string) {
  if (layers.at(-1)?.name === name) history.back()
}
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
  switch (item.Type) {
    case 'MusicAlbum': case 'Playlist': return { page: 'album', id: item.Id }
    case 'MusicArtist': return { page: 'artist', id: item.Id }
    case 'Person': return { page: 'person', id: item.Id }
    case 'Genre': case 'MusicGenre': return { page: 'genre', id: item.Id }
    case 'BoxSet': return { page: 'collection', id: item.Id }
    case 'TvChannel': case 'LiveTvChannel': case 'Audio': case 'Photo': return null
    default:
  }
  if (FOLDERS.has(item.Type ?? '')) return { page: item.CollectionType === 'livetv' ? 'livetv' : 'library', id: item.Id }
  return { page: 'title', id: item.Id }
}
