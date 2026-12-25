// What a library's page asks for.
import type { Client, Query } from '../api/client'
import type { Item, ItemsResult } from '../api/types'
import { filterCount, optionsQuery, plainOptions, SORTS, type LibraryOptions, type SortKey } from './preferences'

export type MusicTab = 'Albums' | 'Artists' | 'Songs' | 'Genres'
export const MUSIC_TABS: MusicTab[] = ['Albums', 'Artists', 'Songs', 'Genres']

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

/** The whole question to the server for one part of the list. */
export function libraryQuery({ library, options, fixed, tab }: LibraryQuery, startIndex: number, limit: number): Query {
  const kind = kindOf(library), types = typesOf(library, tab), query: Query = { ...optionsQuery(options), startIndex, limit }, keys = SORTS[options.sort][0]
  if (!fixed) query.parentId = library.Id
  // A song's sort name starts with its track number.
  if (kind === 'music' && tab === 'Songs') query.sortBy = keys.replace('SortName', 'Name')
  // A show is as new as its newest episode, as it is on the home page.
  if (kind === 'tvshows' && options.sort === 'added') query.sortBy = 'DateLastContentAdded,SortName'
  if (!types || kind === 'books') {
    // A folder's own order, with folders before the files next to them.
    query.sortBy = `IsFolder,${keys}`
    query.sortOrder = `Ascending,${query.sortOrder}`
    if (filterCount(options)) query.recursive = true
  } else Object.assign(query, { recursive: true, includeItemTypes: types })
  return { ...query, ...fixed }
}
export async function fetchLibrary(asked: LibraryQuery, from: Client, start: number, limit: number): Promise<ItemsResult> {
  const isMusic = kindOf(asked.library) === 'music'
  if (isMusic && asked.tab === 'Artists') return from.artists(asked.library.Id, true, { ...optionsQuery(asked.options), startIndex: start, limit })
  if (isMusic && asked.tab === 'Genres') { const all = await from.musicGenres(asked.library.Id); return { Items: all, TotalRecordCount: all.length } }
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
  const sorted = counts.toSorted((a, b) => a.index - b.index || (a.letter < b.letter ? -1 : 1))
  return sorted.filter((one, i) => (sorted[i + 1]?.index ?? total) > one.index)
}
export async function fetchLetters(asked: LibraryQuery, from: Client, total: number): Promise<Letter[]> {
  const { library, options, fixed, tab } = asked, isArtists = kindOf(library) === 'music' && tab === 'Artists'
  const found = await Promise.all([...'ABCDEFGHIJKLMNOPQRSTUVWXYZ'].map(async (letter): Promise<Letter | null> => {
    const query: Query = { ...optionsQuery(options), nameLessThan: letter, limit: 0, enableTotalRecordCount: true }
    const result = isArtists ? await from.artists(library.Id, true, query) : await from.items({ ...query, recursive: true, includeItemTypes: typesOf(library, tab), ...(fixed ?? { parentId: library.Id }) })
    return result.TotalRecordCount == null ? null : { letter, index: result.TotalRecordCount }
  }))
  return startsOf([{ letter: '#', index: 0 }, ...found.filter((one) => one !== null)], total)
}
