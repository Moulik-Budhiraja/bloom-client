// What each kind of page fetches. A page and whatever fetches ahead of time ask in the same way, so that what one of them has serves the other.
import type { Client } from '../api/client'
import type { Item } from '../api/types'
import { contents } from '../player/queue'
import { client } from './accounts'
import { canHover } from './device'
import { fetchAhead, type Request } from './pages'
import { lookUp } from './router'

const none = () => null

export interface TitleData {
  item: Item
  /** For a show, the episode that Play would start. */
  upNext?: Item | null
  seasons: Item[]
  similar: Item[]
  extras: Item[]
  collections: Item[]
  trailer?: Item | null
  /** The episodes of the season it opens with. */
  episodes?: Record<string, Item[]>
}
/** The season to carry on with. */
export function openingSeason({ item, seasons, upNext }: TitleData): Item | undefined {
  const wanted = item.Type === 'Episode' ? item.SeasonId : upNext?.SeasonId
  return seasons.find((one) => one.Id === wanted) ?? seasons.find((one) => one.IndexNumber !== 0) ?? seasons[0]
}

/** Whether the account wants to see episodes that the server doesn't have. */
export const showsMissing = { value: false }
/** `found` is told about the title itself, before what belongs to it is in. */
export const titleRequest = (id: string, found?: (item: Item) => void): Request<TitleData> => ({
  key: `title/${id}`,
  fetch: async (from) => {
    const item = await from.item(id), show = item.Type === 'Series' ? item.Id : item.Type === 'Episode' ? item.SeriesId : undefined, missing = showsMissing.value
    found?.(item)
    const [similar, extras, trailers, collections, seasons, upNext] = await Promise.all([
      item.Type === 'Episode' ? [] : from.similar(item).catch(() => []), item.SpecialFeatureCount ? from.extras(id).catch(() => []) : [], item.LocalTrailerCount ? from.trailers(id).catch(() => []) : [],
      item.Type === 'Movie' || item.Type === 'Series' ? from.collectionsWith(id).catch(() => []) : [], show ? from.seasons(show, missing).catch(() => []) : [], item.Type === 'Series' ? nextOf(from, item.Id) : null,
    ])
    const made: TitleData = { item, upNext, seasons, similar, extras, collections, trailer: trailers[0] }, season = openingSeason(made)
    const episodes = show && season ? await from.episodes(show, season.Id, missing).catch(none) : null
    if (episodes) made.episodes = { [season!.Id]: episodes }
    return made
  },
})

/** The episode to carry on with: one that's half watched, then the next one, then the first. */
async function nextOf(from: Client, series: string): Promise<Item | null> {
  const base = { parentId: series, recursive: true, includeItemTypes: 'Episode', limit: 1, fields: 'Overview', isMissing: false }
  const half = await from.items({ ...base, filters: 'IsResumable', sortBy: 'DatePlayed', sortOrder: 'Descending' }).then((found) => found.Items[0], none)
  if (half) return half
  const next = await from.nextUp({ series, limit: 1 }).then((found) => found[0], none)
  if (next) return next
  const first = await from.items({ ...base, sortBy: 'ParentIndexNumber,IndexNumber', limit: 40 }).then((found) => found.Items, () => [])
  return first.find((one) => one.ParentIndexNumber !== 0) ?? first[0] ?? null
}

export interface SetData { item: Item; items: Item[] }
export const collectionRequest = (id: string): Request<SetData> => ({
  key: `set/${id}`,
  fetch: async (from) => { const [item, items] = await Promise.all([from.item(id), from.items({ parentId: id, sortBy: 'PremiereDate,ProductionYear,SortName' })]); return { item, items: items.Items } },
})
/** An album or a playlist, with its songs in order. */
export const albumRequest = (id: string): Request<SetData> => ({
  key: `album/${id}`,
  fetch: async (from) => {
    const known = lookUp(id)
    if (known?.Type) { const [item, items] = await Promise.all([from.item(id), contents(from, known)]); return { item, items } }
    const item = await from.item(id)
    return { item, items: await contents(from, item) }
  },
})

export interface PersonData { item: Item; movies: Item[]; shows: Item[]; episodes: Item[] }
export const personRequest = (id: string): Request<PersonData> => ({
  key: `person/${id}`,
  fetch: async (from) => {
    const work = (includeItemTypes: string) => from.items({ personIds: id, recursive: true, includeItemTypes, sortBy: 'PremiereDate,ProductionYear', sortOrder: 'Descending', limit: 100 }).then((found) => found.Items, () => [])
    const [item, movies, shows, episodes] = await Promise.all([from.item(id), work('Movie'), work('Series'), work('Episode')])
    return { item, movies, shows, episodes }
  },
})

export interface ArtistData { item: Item; albums: Item[]; songs: Item[]; similar: Item[] }
export const artistRequest = (id: string): Request<ArtistData> => ({
  key: `artist/${id}`,
  fetch: async (from) => {
    const [item, albums, songs, similar] = await Promise.all([
      from.item(id), from.items({ albumArtistIds: id, recursive: true, includeItemTypes: 'MusicAlbum', sortBy: 'PremiereDate,ProductionYear,SortName', sortOrder: 'Descending' }),
      from.items({ artistIds: id, recursive: true, includeItemTypes: 'Audio', sortBy: 'PlayCount,SortName', sortOrder: 'Descending,Ascending', limit: 5 }), from.similar({ Id: id }).catch(() => []),
    ])
    return { item, albums: albums.Items, songs: songs.Items, similar }
  },
})

export const suggestionsRequest: Request<Item[]> = { key: 'suggestions', fetch: (from) => from.suggestions('Movie,Series') }
/** Every film, show and collection, for searching without waiting. */
export const titlesRequest: Request<Item[]> = {
  key: 'titles', fetch: async (from) => (await from.items({ includeItemTypes: 'Movie,Series,BoxSet', recursive: true, sortBy: 'SortName', limit: 4000, enableTotalRecordCount: false, fields: 'PrimaryImageAspectRatio,OriginalTitle' })).Items,
}

export function requestFor(item: Item): Request<unknown> | null {
  switch (item.Type) {
    case 'Movie': case 'Series': case 'Episode': return titleRequest(item.Id)
    case 'BoxSet': return collectionRequest(item.Id)
    case 'MusicAlbum': case 'Playlist': return albumRequest(item.Id)
    case 'MusicArtist': return artistRequest(item.Id)
    case 'Person': return personRequest(item.Id)
    default: return null
  }
}
let waiting = 0
/** Fetches the page of what the pointer rests on, so that it's complete when it opens. */
export function prefetch(item: Item) {
  if (!canHover) return
  clearTimeout(waiting)
  waiting = window.setTimeout(() => { const request = requestFor(item); if (request && client.value) fetchAhead(request, client.value) }, 90)
}
