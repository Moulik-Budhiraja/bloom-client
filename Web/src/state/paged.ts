// Pages of a long list, fetched as they come into view, so that any part of it can be reached at once.
import { batch, signal } from '@preact/signals'
import type { Item, ItemsResult } from '../api/types'
import { keyFor, store } from './pages'
import { disk } from './storage'

type Fetch = (start: number, limit: number) => Promise<ItemsResult>
export const PAGE = 100
/** How many are asked for at a time when all of a list is wanted. */
const PART = 1000
/** Lists up to this long come in whole by themselves. */
export const USUAL = 2000

export class PagedItems {
  count = signal<number | null>(null)
  items = signal<Record<number, Item>>({})
  failure = signal<string | null>(null)
  /** The question that what's on the screen is the answer to. */
  private key = ''
  private fetch: Fetch | null = null
  private loading = new Map<number, Promise<void>>()
  private fresh = new Set<number>()
  private whole: Promise<Item[]> | null = null
  private seen: [from: number, to: number] = [0, 0]
  /** Goes up when the list starts again, so that what was asked for before doesn't end up in it. */
  private generation = 0
  private turn = 0

  /** A list that's known by name shows the copy that's here from the first moment on, before it's asked for again. */
  constructor(name?: string) {
    const key = name && keyFor(name), saved = key && store.get<ItemsResult>(key)
    if (key && saved) { this.key = key; this.show(saved, false) }
  }

  /** Starts again with a new query. What's on the screen stays until the first page is in, unless there's a copy of the page that's wanted. */
  async reset(name: string, fetch: Fetch) {
    const key = keyFor(name), turn = ++this.turn
    if (this.key === key) this.begin(key, fetch)
    else {
      let saved = store.get<ItemsResult>(key)
      if (!saved && this.count.value === null) { saved = await disk.read<ItemsResult>(key); if (turn !== this.turn) return; if (saved) store.set(key, saved, 0) }
      if (saved) { this.begin(key, fetch); this.show(saved, false) }
    }
    if (this.key === key && store.get(key) !== undefined && store.age(key) < 60) { for (const at of Object.keys(this.items.value)) this.fresh.add(Math.floor(Number(at) / PAGE)); return this.fill() }
    try {
      const first = await fetch(0, PAGE)
      if (turn !== this.turn) return
      const isKnown = this.key === key
      if (!isKnown) this.begin(key, fetch)
      this.failure.value = null
      this.show(first, isKnown)
      this.fresh.add(0)
      store.set(key, first)
      disk.write(key, first)
      this.fill()
    } catch (error) {
      if (turn !== this.turn) return
      // What another question brought isn't the answer to this one.
      batch(() => { if (this.key !== key) { this.begin('', null); this.items.value = {}; this.count.value = null } this.failure.value = (error as Error).message })
    }
  }
  private begin(key: string, fetch: Fetch | null) {
    this.generation++
    this.key = key
    this.fetch = fetch
    this.loading.clear()
    this.fresh.clear()
    this.whole = null
  }

  private show(first: ItemsResult, keeps: boolean) {
    const total = Math.max(first.TotalRecordCount ?? 0, first.Items.length)
    batch(() => {
      // The rest of the same list stays where it is until it has been fetched again too.
      const isSame = keeps && total === this.count.value && first.Items.every((item, i) => this.items.value[i]?.Id === item.Id)
      const next: Record<number, Item> = isSame ? { ...this.items.value } : {}
      if (!isSame) this.fresh.clear()
      first.Items.forEach((item, i) => { next[i] = item })
      this.items.value = next
      this.count.value = total
    })
  }

  /** Tells which places are on the screen, or nearly. */
  see(from: number, to: number) { this.seen = [from, to]; this.fill() }
  /** Nobody scrolls when a list starts again, so what's on the screen is asked for without that. */
  private fill() { for (let at = Math.floor(this.seen[0] / PAGE) * PAGE; at < this.seen[1]; at += PAGE) this.need(at) }

  /** Makes sure that a place in the list is there, or on its way. */
  need(index: number): Promise<void> {
    const page = Math.floor(index / PAGE), count = this.count.value
    if (this.fresh.has(page) || count === null || index >= count || !this.fetch) return Promise.resolve()
    const running = this.loading.get(page)
    if (running) return running
    const current = this.generation
    const job = this.fetch(page * PAGE, PAGE).then(({ Items: found }) => {
      if (current !== this.generation) return
      this.fresh.add(page)
      if (!found.length) return
      const all = { ...this.items.value }
      found.forEach((item, i) => { all[page * PAGE + i] = item })
      this.items.value = all
    }, () => {}).then(() => { if (current === this.generation) this.loading.delete(page) })
    this.loading.set(page, job)
    return job
  }

  /** Brings in the rest of a list of a usual length a page at a time, so that scrolling through it never catches up. */
  async needRest(stopped = () => false) {
    const current = this.generation, count = this.count.value ?? 0
    if (count > USUAL) return
    for (let start = PAGE; start < count && current === this.generation && !this.whole && !stopped(); start += PAGE) {
      await this.need(start)
      if (!this.fresh.has(start / PAGE)) break
    }
  }

  /** Whether what's here is the answer to this question, and not still to the one before. */
  isFor(name: string) { return this.key === keyFor(name) }
  get isWhole() { return Object.keys(this.items.value).length >= (this.count.value ?? 0) }
  /** Everything in the list, also what was never scrolled to. */
  all(): Promise<Item[]> {
    if (this.isWhole || !this.fetch) return Promise.resolve(this.loaded)
    if (this.whole) return this.whole
    const made = this.whole = this.fetchAll(this.fetch, this.count.value!)
    made.catch(() => { if (this.whole === made) this.whole = null })
    return made
  }
  /** It goes on with its own question when the page moves on to another. A server can take seconds for each thousand. */
  private async fetchAll(fetch: Fetch, count: number): Promise<Item[]> {
    const current = this.generation, found = { ...this.items.value }
    for (let start = 0; start < count; start += PART) {
      let place = start
      while (found[place]) place++
      if (place >= Math.min(count, start + PART)) continue
      const { Items: part } = await fetch(start, PART), placed = Object.fromEntries(part.map((item, i) => [start + i, item]))
      Object.assign(found, placed)
      if (current !== this.generation) continue
      this.items.value = { ...this.items.value, ...placed }
      for (let at = start; at < start + part.length; at += PAGE) this.fresh.add(at / PAGE)
    }
    return Object.values(found)
  }
  private placeOf(item: Item) { const all = this.items.value; return Number(Object.keys(all).find((at) => all[Number(at)].Id === item.Id) ?? -1) }
  /** What's here around an item, up to the first gaps. */
  around(item: Item): Item[] {
    const all = this.items.value, at = this.placeOf(item)
    if (at < 0) return [item]
    let from = at, to = at
    while (all[from - 1]) from--
    while (all[to + 1]) to++
    return Array.from({ length: to - from + 1 }, (_, i) => all[from + i])
  }
  /** Makes sure that some of what's before and after an item is there. */
  async needNear(item: Item, before: number, after: number) {
    const at = this.placeOf(item), jobs: Promise<void>[] = []
    for (let start = Math.floor(Math.max(0, at - before) / PAGE) * PAGE; start <= at + after; start += PAGE) jobs.push(this.need(start))
    await Promise.all(jobs)
  }
  /** What's here, in order. There can be gaps between the parts that were scrolled to. */
  get loaded(): Item[] { const all = this.items.value; return Object.keys(all).map(Number).sort((a, b) => a - b).map((at) => all[at]) }
}
