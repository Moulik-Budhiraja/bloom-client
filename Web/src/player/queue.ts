// Works out what "Play" means for each kind of item.
import type { Client } from '../api/client'
import { isLookedAt, isMissing, isPlayed, isProgram, isPlayableFolder, resumePosition } from '../api/item'
import type { Item } from '../api/types'

export interface Built { items: Item[]; start: number }
const from = (items: Item[], start = 0): Built => ({ items, start })

export function shuffled<T>(items: T[]): T[] {
  const all = [...items]
  for (let i = all.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [all[i], all[j]] = [all[j], all[i]] }
  return all
}
const first = (...places: number[]) => places.find((place) => place >= 0) ?? 0

export async function build(client: Client, item: Item, isShuffled = false): Promise<Built> {
  switch (item.Type) {
    case 'Episode': {
      if (isShuffled || !item.SeriesId) return from([item])
      const episodes = (await client.episodes(item.SeriesId).catch(() => [] as Item[])).filter((one) => !isMissing(one))
      if (!episodes.some((one) => one.Id === item.Id)) return from([item])
      // Specials come first in the list, and shouldn't follow the last regular episode or be reached from the first.
      const list = item.ParentIndexNumber === 0 ? episodes : episodes.filter((one) => one.ParentIndexNumber !== 0)
      return withoutCopies(list, list.findIndex((one) => one.Id === item.Id))
    }
    case 'Series': {
      const [all, nextList] = await Promise.all([
        client.episodes(item.Id),
        isShuffled ? Promise.resolve([] as Item[]) : client.nextUp({ series: item.Id, limit: 1 }).catch(() => [] as Item[]),
      ])
      const episodes = all.filter((one) => !isMissing(one) && one.ParentIndexNumber !== 0)
      if (isShuffled) return from(shuffled(withoutCopies(episodes, 0).items))
      const next = nextList[0]
      return withoutCopies(episodes, first(episodes.findIndex((one) => resumePosition(one) > 0), next ? episodes.findIndex((one) => one.Id === next.Id) : -1, episodes.findIndex((one) => !isPlayed(one))))
    }
    case 'Season': {
      const episodes = (await client.episodes(item.SeriesId ?? item.ParentId ?? '', item.Id)).filter((one) => !isMissing(one))
      if (isShuffled) return from(shuffled(withoutCopies(episodes, 0).items))
      return withoutCopies(episodes, first(episodes.findIndex((one) => resumePosition(one) > 0), episodes.findIndex((one) => !isPlayed(one))))
    }
    case 'TvChannel': case 'LiveTvChannel': {
      // The other channels come along so that next and previous change channel.
      const channels = await client.channels().catch(() => [] as Item[]), at = channels.findIndex((one) => one.Id === item.Id)
      return at < 0 ? from([item]) : from(channels, at)
    }
    default:
  }
  if (item.IsFolder || isPlayableFolder(item)) { const items = (await contents(client, item)).filter((one) => !isLookedAt(one)); return from(isShuffled ? shuffled(items) : items) }
  if ((item.Type === 'Movie' || item.Type === 'Video') && (item.PartCount ?? 1) > 1) return from([item, ...await client.additionalParts(item.Id).catch(() => [])])
  if (isProgram(item) && item.ChannelId) return build(client, { Id: item.ChannelId, Name: item.ChannelName, Type: 'TvChannel' })
  return from([item])
}

/** A library can hold the same episode twice, say in 1080p and 4K. Plays each one once, staying with the copy that was started. */
export function withoutCopies(episodes: Item[], start: number): Built {
  const chosen = episodes[start]
  if (!chosen) return from(episodes)
  const number = (one: Item) => (one.IndexNumber != null ? `${one.ParentIndexNumber ?? -1}/${one.IndexNumber}` : one.Id)
  const copies = new Map<string, Item[]>()
  for (const one of episodes) copies.set(number(one), [...copies.get(number(one)) ?? [], one])
  const place = Math.max(0, copies.get(number(chosen))!.findIndex((one) => one.Id === chosen.Id))
  const items = episodes.filter((one) => { const same = copies.get(number(one))!; return same[Math.min(place, same.length - 1)].Id === one.Id })
  return from(items, Math.max(0, items.findIndex((one) => one.Id === chosen.Id)))
}

/** A list another device asked for. For an episode the server sends the rest of the show along, copies included. */
export function sent(items: Item[], start: number): Built {
  const show = items[0]?.SeriesId
  return show && items.every((one) => one.Type === 'Episode' && one.SeriesId === show) ? withoutCopies(items, start) : from(items, start)
}

/** Everything inside a folder, in its natural order. */
export async function contents(client: Client, item: Item): Promise<Item[]> {
  const list = async (query: Record<string, string | number>) => (await client.items({ recursive: true, ...query })).Items
  switch (item.Type) {
    case 'Series': return (await client.episodes(item.Id)).filter((one) => !isMissing(one))
    case 'Season': return (await client.episodes(item.SeriesId ?? item.ParentId ?? '', item.Id)).filter((one) => !isMissing(one))
    case 'Playlist': return client.playlistItems(item.Id)
    case 'MusicAlbum': return list({ parentId: item.Id, includeItemTypes: 'Audio', sortBy: 'ParentIndexNumber,IndexNumber,SortName' })
    case 'MusicArtist': return list({ artistIds: item.Id, includeItemTypes: 'Audio', sortBy: 'PremiereDate,ProductionYear,Album,ParentIndexNumber,IndexNumber', limit: 1000 })
    case 'MusicGenre': case 'Genre': return list({ genreIds: item.Id, includeItemTypes: item.Type === 'MusicGenre' ? 'Audio' : 'Movie,Episode', sortBy: 'Random', limit: 300 })
    case 'BoxSet': {
      const children = (await client.items({ parentId: item.Id, sortBy: 'PremiereDate,ProductionYear,SortName' })).Items
      return (await Promise.all(children.map((child) => (child.IsFolder ? contents(client, child) : [child])))).flat()
    }
    default: return (await list({ parentId: item.Id, filters: 'IsNotFolder', sortBy: 'SortName', limit: 1000 })).filter((one) => !isMissing(one))
  }
}
