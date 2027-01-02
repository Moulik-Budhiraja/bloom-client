// Discovery deals in titles, not files. A film and a show with the same TMDB number are different titles.
import type { Client } from '../api/client'
import { distinct, listed, pathFor, type SeerrTitle } from '../api/listing'
import type { Item } from '../api/types'
import { client } from './accounts'
import { categorySources, feeds, type Category, type Source } from './categories'
import { requestsEnabled, seerrGet } from './seerr'
import { collectCategory, categoryLibrary, forYou, isDismissed, tasteCatalog, tastePlan } from './taste'

export function owned(items: Item[]) {
  const copies = new Map<string, Item>()
  for (const item of items) {
    const path = pathFor(item)
    if (path && !item.Seerr) copies.set(path, item)
  }
  return (item: Item) => item.Seerr ? copies.get(pathFor(item)) ?? item : item
}

export function together(...lists: Item[][]): Item[] {
  const seen = new Set<string>(), all: Item[] = []
  for (let i = 0; lists.some((list) => i < list.length); i++) {
    for (const list of lists) {
      const item = list[i]
      if (!item) continue
      const key = pathFor(item) || item.Id
      if (!seen.has(key)) { seen.add(key); all.push(item) }
    }
  }
  return all
}

interface Listing { results?: SeerrTitle[]; parts?: SeerrTitle[]; cast?: SeerrTitle[]; crew?: SeerrTitle[]; totalPages?: number }
async function sourcePage(source: Source, page: number) {
  const credits = source.path.endsWith('/combined_credits')
  const data = await seerrGet<Listing>(source.path, credits ? undefined : { ...source.query, page })
  const results = credits ? [...data.cast ?? [], ...data.crew ?? []] : data.results ?? []
  return { items: distinct(results.map((one) => listed(one, source.type))), more: !credits && results.length > 0 && (data.totalPages ? page < data.totalPages : results.length >= 20) }
}

function collections(catalog: Item[]) {
  const seen = new Set<string>()
  return [...catalog].sort((a,b) => (b.UserData?.LastPlayedDate ?? '').localeCompare(a.UserData?.LastPlayedDate ?? '')).flatMap((item) => {
    const id = item.ProviderIds?.TmdbCollection
    if (!id || !/^\d+$/.test(id) || seen.has(id)) return []
    seen.add(id)
    return [id]
  })
}

const active = (owner: Client) => { if (client.peek() !== owner) throw Error('The account changed.') }

export async function plan(owner: Client) {
  const next = await tastePlan(owner).catch(() => [] as Category[])
  return [feeds.forYou, ...next.slice(0, 1), feeds.new, ...next.slice(1, 3), feeds.popular, feeds.missing, ...next.slice(3, 5), feeds.coming, ...next.slice(5)]
}

export type Filter = 'All' | 'Movies' | 'Shows'
const fits = (item: Item, filter: Filter) => filter === 'All' || item.Type === (filter === 'Movies' ? 'Movie' : 'Series')

/** Keep the sources that still have another page. If the network fails, retry the same page. */
export class Discovery {
  private sources: Source[]
  private page = 1
  private contributed = new Set<string>()
  private sets?: string[]
  done = false
  constructor(private owner: Client, private category: Category, private filter: Filter = 'All') {
    this.sources = categorySources(category).filter(({ type }) => !type || filter === 'All' || type === (filter === 'Movies' ? 'movie' : 'tv'))
  }

  async next() {
    const { owner, category, filter, page } = this
    if (this.done) return []
    active(owner)
    const catalog = await tasteCatalog(owner).catch(() => [] as Item[]), resolve = owned(catalog)
    active(owner)
    const library = page === 1 && !['missing', 'forYou'].includes(category.kind) ? categoryLibrary(owner, category).catch(() => [] as Item[]) : []
    let remains: Source[] = [], remote: Item[], more = false
    if (!requestsEnabled.peek()) remote = []
    else if (category.kind === 'missing') {
      const sets = this.sets ??= collections(catalog), start = (page - 1) * 4
      const parts = await Promise.allSettled(sets.slice(start, start + 4).map((id) => seerrGet<Listing>('/collection/' + id)))
      if (parts.length && parts.every((one) => one.status === 'rejected')) throw Error('Couldn’t load the collections.')
      remote = distinct(parts.flatMap((part) => part.status === 'fulfilled' ? (part.value.parts ?? []).map((item) => listed(item)) : []))
      more = start + 4 < sets.length
    } else {
      const groups = await Promise.allSettled(this.sources.map((source) => sourcePage(source, page)))
      const results = groups.flatMap((group) => group.status === 'fulfilled' ? [group.value.items] : [])
      const failure = groups.find((one) => one.status === 'rejected')
      if (!results.length && failure && !(await library).length) throw failure.reason
      remains = this.sources.filter((_, i) => { const result = groups[i]; return result.status === 'fulfilled' && result.value.more })
      remote = together(...results)
      more = remains.length > 0
    }
    active(owner)
    remote = remote.filter((item) => item.Type !== 'Person' && fits(item, filter) && !isDismissed(item))
    collectCategory(owner, category, remote)
    if (category.kind === 'forYou') remote = (await forYou(owner, remote, page === 1)).filter((item) => fits(item, filter))
    const available = await library
    active(owner)
    const found = together(remote.map(resolve), available.filter((one) => fits(one, filter)))
    const items = found.filter((item) => {
      if (['missing', 'forYou'].includes(category.kind) && (!item.Seerr || (item.Seerr.mediaInfo?.status ?? 1) > 1)) return false
      if (this.contributed.has(item.Id)) return false
      this.contributed.add(item.Id)
      return true
    })
    this.page++
    this.sources = remains
    this.done = !more
    return items
  }
}
