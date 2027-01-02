// What each kind of page fetches. A page and whatever fetches ahead of time ask in the same way, so that what one of them has serves the other.
import { ServerError, type Client } from '../api/client'
import { isMissing } from '../api/item'
import type { Item, ItemsResult } from '../api/types'
import { contents } from '../player/queue'
import { store, type Request } from './pages'
import { catalogWithSets, tasteSuggestions } from './taste'
import { lookUp } from './router'

export interface TitleData {
  item: Item
  /** For a show, the episode that Play would start. */
  upNext?: Item | null
  /** The first playable episode is only a stand-in until the server can answer again. */
  isGuess?: boolean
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
export const titleRequest = (id: string, found?: (item: Item) => void, listed = lookUp(id), ready?: (page: TitleData) => void): Request<TitleData> => ({
  key: `title/${id}`,
  fetch: async (from, signal) => {
    const missing = showsMissing.value, whole = from.item(id), previous = store.get<TitleData>(`${from.accountKey}/title/${id}`)
    const others = (title: Item) => {
      // Related handles movies and shows once their full details are here.
      const catalog = title.Type === 'Movie' || title.Type === 'Series'
      return {
        similar: catalog || title.Type === 'Episode' ? [] : from.similar({ Id: id }).catch(() => previous?.similar ?? []),
        collections: catalog ? from.collectionsWith(id).catch(() => previous?.collections ?? []) : [],
        run: runOf(from, title, id, missing, previous),
      }
    }
    const early = listed?.Type === 'Movie' || listed?.Type === 'Series' || (listed?.Type === 'Episode' && listed.SeriesId && listed.SeasonId) ? others(listed) : null
    const item = await whole
    if (!signal.aborted) found?.(item)
    const rows = early ?? others(item)
    const extra = item.SpecialFeatureCount ? from.extras(id).catch(() => previous?.extras ?? []) : []
    const local = item.LocalTrailerCount ? from.trailers(id).then((list) => list[0], () => previous?.trailer) : undefined
    const run = await rows.run
    // The play target and the season needn't wait indefinitely for optional rows.
    const timer = !previous && ready ? setTimeout(() => {
      if (!signal.aborted) ready({ item, similar: [], extras: [], collections: [], ...run })
    }, 1000) : undefined
    try {
      const [similar, collections, extras, trailer] = await Promise.all([rows.similar, rows.collections, extra, local])
      return { item, similar, extras, collections, trailer, ...run }
    } finally { clearTimeout(timer) }
  },
})

/** The seasons of a show, the episode to carry on with, and the episodes of its season. Nothing else a page shows has to be in for this. */
async function runOf(from: Client, title: Item, id: string, missing: boolean, previous?: TitleData): Promise<Pick<TitleData, 'upNext' | 'seasons' | 'episodes' | 'isGuess'>> {
  const isShow = title.Type === 'Series', show = isShow ? id : title.Type === 'Episode' ? title.SeriesId : undefined
  if (!show) return { upNext: null, seasons: [] }
  const [seasons, started] = await Promise.all([
    from.seasons(show, missing).catch(() => previous?.seasons ?? []),
    isShow ? startedIn(from, id, previous) : null,
  ])
  const season = openingSeason({ item: title, seasons, upNext: started?.episode })
  const episodes = season ? await from.episodes(show, season.Id, missing).catch(() => previous?.episodes?.[season.Id]) : undefined
  // Nobody has begun with it, so it's the first one, which is in that list already.
  const upNext = !isShow ? null : started?.episode ?? episodes?.find((one) => one.ParentIndexNumber !== 0 && !isMissing(one)) ?? await firstOf(from, id, previous?.upNext)
  return { upNext, seasons, ...started?.isGuess && { isGuess: true }, ...(episodes && { episodes: { [season!.Id]: episodes } }) }
}

const anEpisode = (series: string) => ({ parentId: series, recursive: true, includeItemTypes: 'Episode', limit: 1, fields: 'Overview,MediaSources', isMissing: false })
/** A half-watched episode never waits for Next Up. If a lookup fails, keep the last place instead of starting the show again. */
async function startedIn(from: Client, series: string, previous?: TitleData) {
  const next = from.nextUp({ series, limit: 1 }).then((found) => ({ episode: found[0] }), (error: unknown) => ({ error }))
  const temporary = (error: unknown) => error instanceof ServerError &&
    (error.kind === 'unreachable' || error.status >= 500 || error.status === 408 || error.status === 429)
  let isGuess = false
  try {
    const half = await from.items({ ...anEpisode(series), filters: 'IsResumable', sortBy: 'DatePlayed', sortOrder: 'Descending' })
    if (half.Items[0]) return { episode: half.Items[0], isGuess: false }
  } catch (error) { isGuess = temporary(error) }
  const result = await next
  if ('episode' in result && result.episode) return { episode: result.episode, isGuess }
  if ('error' in result && temporary(result.error)) isGuess = true
  if (isGuess && previous?.upNext) return { episode: previous.upNext, isGuess: previous.isGuess }
  return { episode: undefined, isGuess }
}
async function firstOf(from: Client, series: string, previous?: Item | null): Promise<Item | null> {
  const first = await from.items({ ...anEpisode(series), sortBy: 'ParentIndexNumber,IndexNumber', limit: 40 }).then((found) => found.Items, () => null)
  return first ? first.find((one) => one.ParentIndexNumber !== 0) ?? first[0] ?? null : previous ?? null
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
    const previous = store.get<PersonData>(`${from.accountKey}/person/${id}`)
    const work = (includeItemTypes: string, before?: Item[]) => from.items({ personIds: id, recursive: true, includeItemTypes, sortBy: 'PremiereDate,ProductionYear', sortOrder: 'Descending', limit: 100 }).then((found) => found.Items, () => before ?? [])
    const [item, movies, shows, episodes] = await Promise.all([from.item(id), work('Movie', previous?.movies), work('Series', previous?.shows), work('Episode', previous?.episodes)])
    return { item, movies, shows, episodes }
  },
})

export interface ArtistData { item: Item; albums: Item[]; songs: Item[]; similar: Item[] }
export const artistRequest = (id: string): Request<ArtistData> => ({
  key: `artist/${id}`,
  fetch: async (from) => {
    const before = store.get<ArtistData>(`${from.accountKey}/artist/${id}`)
    const [item, albums, songs, similar] = await Promise.all([
      from.item(id), from.items({ albumArtistIds: id, recursive: true, includeItemTypes: 'MusicAlbum', sortBy: 'PremiereDate,ProductionYear,SortName', sortOrder: 'Descending' }),
      from.items({ artistIds: id, recursive: true, includeItemTypes: 'Audio', sortBy: 'PlayCount,SortName', sortOrder: 'Descending,Ascending', limit: 5 }), from.similar({ Id: id }).catch(() => before?.similar ?? []),
    ])
    return { item, albums: albums.Items, songs: songs.Items, similar }
  },
})

export const suggestionsRequest: Request<Item[]> = { key: 'suggestions', fetch: tasteSuggestions }
/** Every film, show and collection, for searching without waiting. */
export const titlesRequest: Request<Item[]> = { key: 'titles', fetch: catalogWithSets }

export interface Favorites { name: string; items: Item[] }
const KINDS = [['Movies', 'Movie'], ['Shows', 'Series'], ['Episodes', 'Episode'], ['Collections', 'BoxSet'], ['Videos', 'Video,MusicVideo'], ['Albums', 'MusicAlbum'], ['Artists', ''], ['Songs', 'Audio'], ['Playlists', 'Playlist'], ['Books', 'Book,AudioBook'], ['Photos', 'Photo'], ['Channels', ''], ['People', '']] as const
async function favorites(from: Client): Promise<Favorites[]> {
  // Looking through the library takes the server as long for one kind as for all of them, so it's asked once.
  const before = store.get<Favorites[]>(`${from.accountKey}/favorites`)
  const old = (name: string) => () => before?.find((one) => one.name === name)?.items ?? []
  const [found, Artists, Channels, People] = await Promise.all([
    from.items({ filters: 'IsFavorite', recursive: true, includeItemTypes: KINDS.map(([, types]) => types).filter(Boolean).join(), sortBy: 'SortName' }).then((all) => all.Items),
    from.artists(undefined, false, { isFavorite: true }).then((all) => all.Items, old('Artists')), from.channels(true).catch(old('Channels')), from.get<ItemsResult>('/Persons', { userId: from.userId, isFavorite: true }).then((all) => all.Items, old('People')),
  ])
  const others: Record<string, Item[]> = { Artists, Channels, People }
  return KINDS.map(([name, types]) => ({ name, items: others[name] ?? found.filter((one) => types.split(',').includes(one.Type ?? '')) })).filter((one) => one.items.length)
}
export const favoritesRequest: Request<Favorites[]> = { key: 'favorites', fetch: favorites }

export function requestFor(item: Item): Request<unknown> | null {
  if (item.Seerr) return null
  switch (item.Type) {
    case 'Movie': case 'Series': case 'Episode': return titleRequest(item.Id, undefined, item)
    case 'BoxSet': return collectionRequest(item.Id)
    case 'MusicAlbum': case 'Playlist': return albumRequest(item.Id)
    case 'MusicArtist': return artistRequest(item.Id)
    case 'Person': return personRequest(item.Id)
    default: return null
  }
}
