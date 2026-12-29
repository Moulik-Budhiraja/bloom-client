import type { Client } from '../api/client'
import { date, runtime, title } from '../api/item'
import type { Item } from '../api/types'

export interface WrappedYear {
  year: number
  movies: number
  episodes: number
  minutes: number
  shows: { item: Item; count: number }[]
  films: Item[]
  genre?: string
  month: string
}

const byTitle = (a: Item, b: Item) => title(a).localeCompare(title(b)) || a.Id.localeCompare(b.Id)
const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']

function lastPlay(stamp?: string) {
  if (!stamp || !/^\d{4}-\d{2}-\d{2}(T|$)/.test(stamp) || stamp.startsWith('0001-')) return null
  // Date accepts dates like February 30, silently counting them in March.
  if (date(stamp.slice(0, 10))?.getUTCDate() !== Number(stamp.slice(8, 10))) return null
  return date(stamp)
}

class Year {
  movies = 0
  episodes = 0
  seconds = 0
  films: Item[] = []
  shows = new Map<string, WrappedYear['shows'][number]>()
  genres = new Map<string, number>()
  counts = months.map(() => 0)

  add(item: Item, month: number) {
    this.counts[month]++
    const seconds = runtime(item)
    if (seconds > 0) this.seconds += seconds
    for (const genre of new Set(item.Genres?.map((name) => name.trim()))) {
      if (genre) this.genres.set(genre, (this.genres.get(genre) ?? 0) + 1)
    }
    if (item.Type === 'Movie') {
      this.movies++
      if (seconds > 0) {
        this.films.push(item)
        this.films.sort((a, b) => runtime(b) - runtime(a) || byTitle(a, b))
        if (this.films.length > 3) this.films.pop()
      }
    } else {
      this.episodes++
      const { SeriesId: Id, SeriesName: Name, SeriesPrimaryImageTag: Primary } = item
      if (!Id || !Name?.trim()) return
      const show = this.shows.get(Id) ?? { item: { Id, Name, Type: 'Series' }, count: 0 }
      show.count++
      if (Primary) show.item.ImageTags = { Primary }
      this.shows.set(Id, show)
    }
  }

  summary(year: number): WrappedYear {
    const monthCount = Math.max(...this.counts)
    return {
      year, movies: this.movies, episodes: this.episodes, minutes: Math.round(this.seconds / 60),
      month: months[this.counts.indexOf(monthCount)],
      genre: [...this.genres].sort(([a, n], [b, m]) => m - n || a.localeCompare(b))[0]?.[0],
      shows: [...this.shows.values()].sort((a, b) => b.count - a.count || byTitle(a.item, b.item)).slice(0, 3),
      films: this.films,
    }
  }
}

/** Jellyfin gives the last play of each item. Its play count includes other years. */
export async function loadWrapped(client: Client, signal: AbortSignal): Promise<WrappedYear[]> {
  const years = new Map<number, Year>(), seen = new Set<string>(), now = Date.now()
  let startIndex = 0, total: number | undefined
  for (;;) {
    signal.throwIfAborted()
    const { Items, TotalRecordCount } = await client.items({
      recursive: true, includeItemTypes: 'Movie,Episode', isPlayed: true, collapseBoxSetItems: false,
      fields: 'Genres', enableImageTypes: 'Primary', sortBy: 'DatePlayed,SortName', sortOrder: 'Descending,Ascending',
      startIndex, limit: 500, enableTotalRecordCount: true,
    }, signal)
    signal.throwIfAborted()
    total = TotalRecordCount ?? total
    if (!Items.length && startIndex >= (total ?? 0)) break
    const before = seen.size
    for (const item of Items) {
      if (!item.Id || seen.has(item.Id)) continue
      seen.add(item.Id)
      if (!item.UserData?.Played || (item.Type !== 'Movie' && item.Type !== 'Episode')) continue
      const played = lastPlay(item.UserData.LastPlayedDate)
      if (!played || played.getTime() > now) continue
      const year = played.getFullYear(), all = years.get(year) ?? new Year()
      all.add(item, played.getMonth())
      years.set(year, all)
    }
    // Don't show a partial year when the server ignores the offset or stops early.
    if (seen.size === before) throw new Error("Couldn't load the rest of your watch history.")
    startIndex += Items.length
    if (total != null && startIndex >= total) break
  }
  return [...years].sort(([a], [b]) => b - a).map(([year, all]) => all.summary(year))
}
