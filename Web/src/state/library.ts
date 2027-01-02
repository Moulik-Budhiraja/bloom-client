// What a library's page asks for.
import { ServerError, type Client, type Query } from '../api/client'
import type { Item, ItemsResult } from '../api/types'
import { store } from './pages'
import { read, write } from './storage'
import { filterCount, libraryOptions, optionsQuery, plainOptions, SORTS, type LibraryOptions, type SortKey } from './preferences'

// Retry only the missing shelf or page, while the person who asked for it is still there.
export async function whileBrowsing<T>(request: () => Promise<T>, signal?: AbortSignal): Promise<T> {
  try { return await request() } catch (error) {
    const stopped = () => !signal || signal.aborted || navigator.onLine === false
    if (!(error instanceof ServerError) || error.kind !== 'unreachable' || stopped()) throw error
    await new Promise((resolve) => setTimeout(resolve, 1000))
    if (stopped()) throw error
    return request()
  }
}

export type MusicTab = 'Albums' | 'Artists' | 'Songs' | 'Genres'
export const MUSIC_TABS: MusicTab[] = ['Albums', 'Artists', 'Songs', 'Genres']

export const LIVE_TABS = ['On now', 'Guide', 'Recordings', 'Scheduled'] as const
export type LiveTab = (typeof LIVE_TABS)[number]

// Local to the device, like the last library. Signing out removes the tab along with the library's filters.
export function lastTab<T extends string>(key: string, choices: readonly T[]): T {
  const tab = read<string>(`library/${key}/tab`)
  return choices.find((choice) => choice === tab) ?? choices[0]
}
export const saveTab = (key: string, tab: MusicTab | LiveTab) => write(`library/${key}/tab`, tab)

/** A preload and a fresh visit both start from the same order, filters and kind of list. */
export function savedQuery(library: Item, account: string): LibraryQuery {
  const key = `${account}/${library.Id}`
  return { library, options: libraryOptions(key) ?? usualOptions(library), tab: kindOf(library) === 'music' ? lastTab(key, MUSIC_TABS) : 'Albums' }
}

export interface LibraryQuery { library: Item; options: LibraryOptions; /** Overrides the library's own query, for genres. */ fixed?: Query; tab: MusicTab }

export const kindOf = (library: Item) => library.CollectionType ?? library.Type ?? ''
const TYPES: Record<string, string> = { movies: 'Movie', tvshows: 'Series', musicvideos: 'MusicVideo', boxsets: 'BoxSet', playlists: 'Playlist', books: 'Book,AudioBook,Folder' }
/** Folders are shown as they are on disk. Everything else lists its films, shows and so on directly. */
export const typesOf = (library: Item, tab: MusicTab) => (kindOf(library) === 'music' ? (tab === 'Songs' ? 'Audio' : 'MusicAlbum') : TYPES[kindOf(library)])
/** The shape of its pictures, when that doesn't depend on what's in it. */
export function shapeIn({ library, fixed }: Pick<LibraryQuery, 'library' | 'fixed'>) {
  switch (kindOf(library)) {
    case 'movies': case 'tvshows': case 'boxsets': case 'books': return 'poster'
    case 'favorites': return fixed?.includeItemTypes === 'MusicAlbum' ? 'square' : 'poster'
    case 'music': case 'playlists': return 'square'
    case 'homevideos': case 'musicvideos': return 'wide'
    default: return null
  }
}
export const usualOptions = (library: Item): LibraryOptions => ({ ...plainOptions, sort: library.CollectionType === 'homevideos' ? 'released' : 'name' })
export const queryKey = ({ library, options, fixed, tab }: LibraryQuery) => `library/${library.Id}/${kindOf(library) === 'music' ? tab : ''}/${Object.entries({ ...optionsQuery(options), ...fixed }).filter(([, value]) => value != null).sort(([a], [b]) => (a < b ? -1 : 1)).map((one) => one.join('=')).join('&')}`

/** Whether folders come first, each with its own order from A to Z. What has something in common, such as a genre, is one list from anywhere. */
export const isByFolder = ({ library, fixed, tab }: Omit<LibraryQuery, 'options'>) => !fixed && (!typesOf(library, tab) || kindOf(library) === 'books')

/** The whole question to the server for one part of the list. */
export function libraryQuery({ library, options, fixed, tab }: LibraryQuery, startIndex: number, limit: number): Query {
  const kind = kindOf(library), types = typesOf(library, tab), query: Query = { ...optionsQuery(options), startIndex, limit }, keys = SORTS[options.sort][0]
  if (!fixed) query.parentId = library.Id
  // A song's sort name starts with its track number.
  if (kind === 'music' && tab === 'Songs') query.sortBy = keys.replace('SortName', 'Name')
  // A show is as new as its newest episode, as it is on the home page.
  if (kind === 'tvshows' && options.sort === 'added') query.sortBy = 'DateLastContentAdded,SortName'
  if (isByFolder({ library, fixed, tab })) {
    // A folder's own order, with folders before the files next to them.
    query.sortBy = `IsFolder,${keys}`
    query.sortOrder = `Ascending,${query.sortOrder}`
    if (filterCount(options)) query.recursive = true
  } else Object.assign(query, { recursive: true, includeItemTypes: types })
  return { ...query, ...fixed }
}
/** Lists in random order. The server would shuffle anew for every part of one, so it's asked for the whole order once. Everyone has their own, because not everyone sees the same titles. */
const orders = new Map<string, { changes: number; time: number; ids: Promise<string[]> }>()
let shuffles = 0
/** What a list is kept under. One in random order is only good until it's shuffled again. */
export const listKey = (asked: LibraryQuery) => queryKey(asked) + (asked.options.sort === 'random' ? `/${shuffles}/${loadedAt}` : '')
const loadedAt = Date.now()
export const shuffleAgain = () => { shuffles++; orders.clear() }
async function fetchShuffled(asked: LibraryQuery, from: Client, start: number, limit: number): Promise<ItemsResult> {
  const key = `${from.accountKey}/${listKey(asked)}`, plain = { enableImages: false, enableUserData: false, fields: undefined, enableImageTypes: undefined }
  const isArtists = kindOf(asked.library) === 'music' && asked.tab === 'Artists', { startIndex: _, limit: __, ...query } = libraryQuery(asked, 0, 0)
  const previous = orders.get(key)
  let order = previous
  if (!previous || start === 0 && (previous.changes !== store.changes || Date.now() - previous.time > 60000)) {
    const answer = isArtists ? from.artists(asked.library.Id, true, { ...optionsQuery(asked.options), ...plain }) : from.items({ ...query, ...plain })
    const ids = answer.then(async (all) => {
      const fresh = all.Items.map((one) => one.Id)
      if (!previous) return fresh
      // Keep the order on a play-count refresh, while admitting new titles and dropping removed ones.
      const remaining = new Set(fresh)
      const kept = (await previous.ids).filter((id) => remaining.delete(id))
      return [...kept, ...remaining]
    })
    order = { ids, changes: store.changes, time: Date.now() }
    orders.set(key, order)
    ids.catch(() => { if (orders.get(key) === order) orders.delete(key) })
  }
  const ids = await order!.ids, wanted = ids.slice(start, start + limit)
  const known = await from.byId(wanted)
  // Something that was deleted since keeps its place, so that nothing else moves.
  return { Items: wanted.map((id) => known.get(id) ?? { Id: id }), TotalRecordCount: ids.length }
}

/** The server gives all genres at once, so the parts of a list come out of the answer that its beginning came from. */
let genres: { key: string; all: Promise<Item[]> } | null = null
async function fetchGenres(library: string, from: Client, start: number, limit: number): Promise<ItemsResult> {
  const key = `${from.accountKey}/${library}`, made = start > 0 && genres?.key === key ? genres : { key, all: from.musicGenres(library) }
  genres = made
  made.all.catch(() => { if (genres === made) genres = null })
  const all = await made.all
  return { Items: all.slice(start, start + limit), TotalRecordCount: all.length }
}

export async function fetchLibrary(asked: LibraryQuery, from: Client, start: number, limit: number): Promise<ItemsResult> {
  if (asked.options.sort === 'random' && !(kindOf(asked.library) === 'music' && asked.tab === 'Genres')) return fetchShuffled(asked, from, start, limit)
  const isMusic = kindOf(asked.library) === 'music'
  if (isMusic && asked.tab === 'Artists') return from.artists(asked.library.Id, true, { ...optionsQuery(asked.options), startIndex: start, limit })
  if (isMusic && asked.tab === 'Genres') return fetchGenres(asked.library.Id, from, start, limit)
  return from.items(libraryQuery(asked, start, limit))
}

export function sortsFor(kind: string): SortKey[] {
  if (kind === 'music') return ['name', 'artist', 'added', 'released', 'played', 'playCount', 'rating', 'random']
  if (['movies', 'tvshows', 'favorites'].includes(kind)) return ['name', 'added', 'released', 'rating', 'critics', 'runtime', 'played', 'parental', 'random']
  return ['name', 'added', 'released', 'rating', 'played', 'random']
}

export interface Letter { letter: string; index: number }
/** Where each letter starts, from how many titles sort before it. Letters that nothing starts with are left out. */
export function startsOf(counts: Letter[], total: number): Letter[] {
  const sorted = [...counts].sort((a, b) => a.index - b.index || (a.letter < b.letter ? -1 : 1))
  return sorted.filter((one, i) => (sorted[i + 1]?.index ?? total) > one.index)
}
const LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
/** The same from a list that's all here, or nothing when the server left out what it goes by. */
export function lettersIn(items: Item[], byFolder = false): Letter[] | null {
  // Folders and the files beside them are sorted separately. A count across both gives the wrong position.
  if (byFolder) {
    const first = new Map<string, number>()
    for (const [index, item] of items.entries()) {
      const start = (item.SortName || item.Name || '').charAt(0).toUpperCase()
      const letter = start && LETTERS.includes(start) ? start : '#'
      if (!first.has(letter)) first.set(letter, index)
    }
    return [...('#' + LETTERS)].flatMap((letter) => first.has(letter) ? [{ letter, index: first.get(letter)! }] : [])
  }
  if (items.some((one) => one.SortName == null)) return null
  const names = items.map((one) => one.SortName!.toLowerCase())
  return startsOf([{ letter: '#', index: 0 }, ...[...LETTERS].map((letter) => ({ letter, index: names.filter((name) => name < letter.toLowerCase()).length }))], items.length)
}
export async function fetchLetters(asked: LibraryQuery, from: Client, total: number, partial?: (letters: Letter[]) => void, signal?: AbortSignal): Promise<Letter[]> {
  const { library, options, tab } = asked, isArtists = kindOf(library) === 'music' && tab === 'Artists'
  const base = isArtists ? optionsQuery(options) : libraryQuery(asked, 0, 0)
  const filtered = (kind: string) => [base.filters, kind].filter(Boolean).join()
  // The two alphabetical runs are counted independently when the server groups folders first.
  const folders = isByFolder(asked) ? (await from.items({ ...base, filters: filtered('IsFolder'), enableTotalRecordCount: true }, signal)).TotalRecordCount : 0
  const mixed = folders != null && folders > 0 && folders < total
  const groups = mixed ? [{ filters: filtered('IsFolder'), size: folders, offset: 0 }, { filters: filtered('IsNotFolder'), size: total - folders, offset: folders }] : [{ filters: base.filters, size: total, offset: 0 }]
  const letters: Letter[] = []
  let complete = true
  for (const { filters, size, offset } of groups) {
    const left = [...LETTERS], found: Letter[] = []
    // All at once they keep the server from everything else for seconds.
    await Promise.all([1, 2].map(async () => {
      for (let letter = left.shift(); letter && !signal?.aborted; letter = left.shift()) {
        const query: Query = { ...base, filters, nameLessThan: letter, limit: 0, enableTotalRecordCount: true }
        const result = await (isArtists ? from.artists(library.Id, true, query) : from.items(query, signal)).catch(() => null)
        if (result?.TotalRecordCount != null) found.push({ letter, index: result.TotalRecordCount })
      }
    }))
    if (found.length !== LETTERS.length) complete = false
    for (const { letter, index } of startsOf([{ letter: '#', index: 0 }, ...found], size)) {
      if (!letters.some((entry) => entry.letter === letter)) letters.push({ letter, index: index + offset })
    }
  }
  if (mixed) letters.sort((a, b) => a.letter < b.letter ? -1 : 1)
  if (!complete) {
    partial?.(letters)
    throw new Error('Some letter counts didn’t arrive.')
  }
  return letters
}
