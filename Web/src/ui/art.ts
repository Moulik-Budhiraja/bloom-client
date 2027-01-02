// Finds the right picture for an item. Episodes, seasons and songs often borrow their parent's.
import type { Client, ImageKind } from '../api/client'
import { isAudio } from '../api/item'
import type { Item, Person, RemoteImage } from '../api/types'
import { forgetAll, read, write } from '../state/storage'

export type Shape = 'poster' | 'square' | 'wide'
export const RATIOS: Record<Shape, number> = { poster: 2 / 3, square: 1, wide: 16 / 9 }

/** A picture the server has, or what to ask its sources for when it has none. */
export interface Art { url: string; missing?: undefined }
export interface MissingArt { url?: undefined; missing: { id: string; kind: ImageKind }[]; width: number }
export type AnyArt = Art | MissingArt

const SQUARE = new Set(['MusicAlbum', 'MusicArtist', 'Audio', 'AudioBook', 'Playlist', 'MusicGenre', 'TvChannel', 'LiveTvChannel', 'PhotoAlbum'])
const WIDE = new Set(['Video', 'MusicVideo', 'Photo', 'Episode', 'Trailer', 'Program', 'LiveTvProgram', 'Recording', 'CollectionFolder', 'UserView', 'Folder'])
export const shapeOf = (item: Item): Shape => (SQUARE.has(item.Type ?? '') ? 'square' : WIDE.has(item.Type ?? '') ? 'wide' : 'poster')

const SIZES = [240, 400, 600, 900, 1280, 1920, 2560, 3840]
/** Rounds up to a few sizes, so the same picture isn't fetched again for every window width. */
export const pixels = (points: number, density = typeof devicePixelRatio === 'undefined' ? 1 : Math.min(3, Math.max(1, devicePixelRatio))) => SIZES.find((one) => one >= points * density) ?? 3840

const image = (client: Client, id: string | undefined, kind: ImageKind, tag: string | undefined, width: number): Art | null => (id && tag ? { url: client.imageUrl(id, kind, tag, width) } : null)
const primary = (item: Item, client: Client, width: number) => image(client, item.Id, 'Primary', item.ImageTags?.Primary, width) ?? image(client, item.ParentPrimaryImageItemId, 'Primary', item.ParentPrimaryImageTag, width)

/** Whether the server has nothing at all for a title that could be looked up. One that only lacks some kinds of picture is left as it is. */
const hasNoPicture = (item: Item) => !item.Seerr && ['Movie', 'Series', 'Season', 'Episode', 'BoxSet'].includes(item.Type ?? '') && !item.ExtraType && !Object.keys(item.ImageTags ?? {}).length && !item.BackdropImageTags?.length
  && !item.SeriesPrimaryImageTag && !item.ParentPrimaryImageTag && !item.ParentBackdropImageTags?.length && !item.ParentThumbImageTag && item.Name != null

export function tmdb(path: string | undefined, width: number, wide = false): Art | null {
  if (!path || !/^\/[\w-]+\.\w+$/.test(path)) return null
  const size = wide ? (width < 1000 ? 'w780' : width <= 1280 ? 'w1280' : 'original') : (width <= 342 ? 'w342' : width <= 500 ? 'w500' : 'w780')
  return { url: `https://image.tmdb.org/t/p/${size}${path}` }
}

export function poster(item: Item, client: Client, width: number): AnyArt | null {
  if (item.Seerr) return tmdb(item.Seerr.posterPath ?? item.Seerr.profilePath, width)
  const isEpisode = item.Type === 'Episode'
  return (isEpisode ? image(client, item.SeriesId, 'Primary', item.SeriesPrimaryImageTag, width) : null)
    ?? (isAudio(item) ? image(client, item.AlbumId, 'Primary', item.AlbumPrimaryImageTag, width) : null)
    ?? primary(item, client, width)
    ?? image(client, item.SeriesId, 'Primary', item.SeriesPrimaryImageTag, width)
    ?? image(client, item.ChannelId, 'Primary', item.ChannelPrimaryImageTag, width)
    ?? (hasNoPicture(item) ? { missing: [isEpisode ? null : item.Id, item.SeriesId, isEpisode ? item.Id : null].flatMap((id) => (id ? [{ id, kind: 'Primary' as const }] : [])), width } : null)
}

const OWN = new Set(['Episode', 'Video', 'MusicVideo', 'Photo', 'Recording', 'Trailer', 'Program', 'LiveTvProgram', 'CollectionFolder', 'UserView', 'Folder', 'PhotoAlbum'])
/** A 16:9 picture: the episode's still, or a film's backdrop. */
export function wide(item: Item, client: Client, width: number): AnyArt | null {
  if (item.Seerr) return tmdb(item.Seerr.backdropPath, width, true)
  const own = OWN.has(item.Type ?? '') || !!item.ExtraType
  return (own ? primary(item, client, width) : null)
    ?? ownBackdrop(item, client, width)
    ?? image(client, item.Id, 'Thumb', item.ImageTags?.Thumb, width)
    ?? image(client, item.ParentThumbItemId, 'Thumb', item.ParentThumbImageTag, width)
    ?? primary(item, client, width)
    ?? missingBackdrop(item, width, own)
}
const ownBackdrop = (item: Item, client: Client, width: number) => image(client, item.Id, 'Backdrop', item.BackdropImageTags?.[0], width) ?? image(client, item.ParentBackdropItemId, 'Backdrop', item.ParentBackdropImageTags?.[0], width)
function missingBackdrop(item: Item, width: number, own: boolean): MissingArt | null {
  if (!hasNoPicture(item)) return null
  return { missing: [...(own ? [{ id: item.Id, kind: 'Primary' as const }] : []), { id: item.SeriesId ?? item.Id, kind: 'Backdrop' }, ...(item.Type === 'Season' || item.Type === 'BoxSet' ? [{ id: item.Id, kind: 'Primary' as const }] : [])], width }
}
export const backdrop = (item: Item, client: Client, width: number): AnyArt | null => item.Seerr ? tmdb(item.Seerr.backdropPath, width, true) : ownBackdrop(item, client, width) ?? missingBackdrop(item, width, item.Type === 'Episode')

/** Whether an upright cover is all there is, which would be blown up past recognition behind a whole window. */
export const hasOnlyCover = (item: Item, client: Client) => shapeOf(item) === 'poster' && !!(item.ImageTags?.Primary || item.Seerr?.posterPath) && !item.ImageTags?.Thumb && !item.ParentThumbImageTag && !backdrop(item, client, 400)
export const hasNothing = (item: Item, client: Client) => !backdrop(item, client, 400) && !wide(item, client, 400) && !poster(item, client, 400)

export const logo = (item: Item, client: Client, width = 1280): AnyArt | null =>
  image(client, item.Id, 'Logo', item.ImageTags?.Logo, width) ?? image(client, item.ParentLogoItemId, 'Logo', item.ParentLogoImageTag, width) ?? (hasNoPicture(item) ? { missing: [{ id: item.SeriesId ?? item.Id, kind: 'Logo' }], width } : null)

export const artOf = (item: Item, shape: Shape, client: Client, width: number) => (shape === 'wide' ? wide(item, client, width) : poster(item, client, width))
/** What lies behind a title's page. A small version is here in no time, and the whole one follows.
 *  The server takes up to a second to make a size it hasn't made before, so these are the ones that the apps for Mac and iPhone ask for too. */
export const behind = (item: Item, client: Client) => backdrop(item, client, pixels(innerWidth) > 1920 ? 3840 : 1920) ?? wide(item, client, 1920)
export const behindAtFirst = (item: Item, client: Client) => backdrop(item, client, 960) ?? wide(item, client, 960)
export const personArt = (person: Person, client: Client, width: number): Art | null => person.Id?.startsWith('tmdb/person/') ? tmdb(person.PrimaryImageTag, width) : image(client, person.Id, 'Primary', person.PrimaryImageTag, width)

export function hashOf(item: Item, shape: Shape): string | undefined {
  for (const kind of shape === 'wide' ? ['Backdrop', 'Primary', 'Thumb'] : ['Primary']) { const found = Object.values(item.ImageBlurHashes?.[kind] ?? {})[0]; if (found) return found }
  return undefined
}

// MARK: Pictures the server doesn't have

type Found = Partial<Record<ImageKind, string>>
const running = new Map<string, Promise<Found>>()
export function clearLookups(owner: string) {
  for (const key of running.keys()) if (key.startsWith(owner + '/')) running.delete(key)
  forgetAll('missing/' + owner + '/')
}

/** Asks the server to search the sources it's set up with. Nothing on the server changes. */
function pictures(id: string, client: Client): Promise<Found> {
  const key = `${client.accountKey}/${id}`, known = running.get(key)
  if (known) return known
  const saved = read<Found>(`missing/${key}`)
  const task: Promise<Found> = saved ? Promise.resolve(saved) : client.remoteImages(id).then((list) => {
    const best = bestOf(list)
    if (running.get(key) === task && Object.keys(best).length) write(`missing/${key}`, best)
    return best
  }, () => { if (running.get(key) === task) running.delete(key); return {} })
  running.set(key, task)
  return task
}

/** Posters and logos with the title on them, and backdrops without. The server lists the best rated first. */
export function bestOf(list: RemoteImage[]): Found {
  const best: Found = {}
  for (const [kind, isTitled] of [['Primary', true], ['Backdrop', false], ['Logo', true]] as const) {
    const choices = list.filter((one) => one.Type === kind && one.Url?.startsWith('https:'))
    const found = (choices.find((one) => !!one.Language === isTitled) ?? choices[0])?.Url
    if (found) best[kind] = found
  }
  return best
}
/** TheMovieDb keeps each picture in a few sizes, and the originals are far bigger than a tile needs. */
export function sized(url: string, width: number): string {
  const size = url.startsWith('https://image.tmdb.org/') ? [500, 780, 1280].find((one) => one >= width * 0.8) : undefined
  return size ? url.replace('/t/p/original/', `/t/p/w${size}/`) : url
}
export async function lookUpMissing({ missing, width }: MissingArt, client: Client): Promise<string | null> {
  for (const { id, kind } of missing) { const found = (await pictures(id, client))[kind]; if (found) return sized(found, width) }
  return null
}
