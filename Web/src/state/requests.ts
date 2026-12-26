// What each kind of page fetches. A page and whatever fetches ahead of time ask in the same way, so that what one of them has serves the other.
import type { Client } from '../api/client'
import { isMissing } from '../api/item'
import type { Item, ItemsResult } from '../api/types'
import { contents } from '../player/queue'
import type { Request } from './pages'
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
export function openingSeason({ item, seasons, upNext }: Pick<TitleData, 'item' | 'seasons' | 'upNext'>): Item | undefined {
  const wanted = item.Type === 'Episode' ? item.SeasonId : upNext?.SeasonId
  return seasons.find((one) => one.Id === wanted) ?? seasons.find((one) => one.IndexNumber !== 0) ?? seasons[0]
}

/** Whether the account wants to see episodes that the server doesn't have. */
export const showsMissing = { value: false }
/** `found` is told about the title itself, before what belongs to it is in. From a list it's known what kind of title this is, so then what belongs to it needn't wait for the title. */
export const titleRequest = (id: string, found?: (item: Item) => void, listed = lookUp(id)): Request<TitleData> => ({
  key: `title/${id}`,
  fetch: async (from) => {
    const missing = showsMissing.value, whole = from.item(id)
    const others = (title: Item) => Promise.all([
      title.Type === 'Episode' ? [] : from.similar({ Id: id }).catch(() => []), title.Type === 'Movie' || title.Type === 'Series' ? from.collectionsWith(id).catch(() => []) : [], runOf(from, title, id, missing),
    ])
    const early = listed?.Type === 'Movie' || listed?.Type === 'Series' || (listed?.Type === 'Episode' && listed.SeriesId && listed.SeasonId) ? others(listed) : null
    const item = await whole
    found?.(item)
    const [[similar, collections, run], extras, trailers] = await Promise.all([early ?? others(item), item.SpecialFeatureCount ? from.extras(id).catch(() => []) : [], item.LocalTrailerCount ? from.trailers(id).catch(() => []) : []])
    return { item, similar, extras, collections, trailer: trailers[0], ...run }
  },
})

/** The seasons of a show, the episode to carry on with, and the episodes of its season. Nothing else a page shows has to be in for this. */
async function runOf(from: Client, title: Item, id: string, missing: boolean): Promise<Pick<TitleData, 'upNext' | 'seasons' | 'episodes'>> {
  const isShow = title.Type === 'Series', show = isShow ? id : title.Type === 'Episode' ? title.SeriesId : undefined
  if (!show) return { upNext: null, seasons: [] }
  const [seasons, started] = await Promise.all([from.seasons(show, missing).catch(() => []), isShow ? startedIn(from, id) : null])
  const season = openingSeason({ item: title, seasons, upNext: started }), episodes = season ? await from.episodes(show, season.Id, missing).catch(none) : null
  // Nobody has begun with it, so it's the first one, which is in that list already.
  const upNext = !isShow ? null : started ?? episodes?.find((one) => one.ParentIndexNumber !== 0 && !isMissing(one)) ?? await firstOf(from, id)
  return { upNext, seasons, ...(episodes && { episodes: { [season!.Id]: episodes } }) }
}

const anEpisode = (series: string) => ({ parentId: series, recursive: true, includeItemTypes: 'Episode', limit: 1, fields: 'Overview', isMissing: false })
/** The episode that's half watched, or the one after the last that was watched. */
async function startedIn(from: Client, series: string): Promise<Item | null> {
  const [half, next] = await Promise.all([from.items({ ...anEpisode(series), filters: 'IsResumable', sortBy: 'DatePlayed', sortOrder: 'Descending' }).then((found) => found.Items[0], none), from.nextUp({ series, limit: 1 }).then((found) => found[0], none)])
  return half ?? next ?? null
}
async function firstOf(from: Client, series: string): Promise<Item | null> {
  const first = await from.items({ ...anEpisode(series), sortBy: 'ParentIndexNumber,IndexNumber', limit: 40 }).then((found) => found.Items, () => [])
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

export interface Favorites { name: string; items: Item[] }
const KINDS = [['Movies', 'Movie'], ['Shows', 'Series'], ['Episodes', 'Episode'], ['Collections', 'BoxSet'], ['Videos', 'Video,MusicVideo'], ['Albums', 'MusicAlbum'], ['Artists', ''], ['Songs', 'Audio'], ['Playlists', 'Playlist'], ['Books', 'Book,AudioBook'], ['Photos', 'Photo'], ['Channels', ''], ['People', '']] as const
async function favorites(from: Client): Promise<Favorites[]> {
  // Looking through the library takes the server as long for one kind as for all of them, so it's asked once.
  const none = () => [] as Item[], [found, Artists, Channels, People] = await Promise.all([
    from.items({ filters: 'IsFavorite', recursive: true, includeItemTypes: KINDS.map(([, types]) => types).filter(Boolean).join(), sortBy: 'SortName' }).then((all) => all.Items),
    from.artists(undefined, false, { isFavorite: true }).then((all) => all.Items, none), from.channels(true).catch(none), from.get<ItemsResult>('/Persons', { userId: from.userId, isFavorite: true }).then((all) => all.Items, none),
  ])
  const others: Record<string, Item[]> = { Artists, Channels, People }
  return KINDS.map(([name, types]) => ({ name, items: others[name] ?? found.filter((one) => types.split(',').includes(one.Type ?? '')) })).filter((one) => one.items.length)
}
export const favoritesRequest: Request<Favorites[]> = { key: 'favorites', fetch: favorites }

export function requestFor(item: Item): Request<unknown> | null {
  switch (item.Type) {
    case 'Movie': case 'Series': case 'Episode': return titleRequest(item.Id, undefined, item)
    case 'BoxSet': return collectionRequest(item.Id)
    case 'MusicAlbum': case 'Playlist': return albumRequest(item.Id)
    case 'MusicArtist': return artistRequest(item.Id)
    case 'Person': return personRequest(item.Id)
    default: return null
  }
}
