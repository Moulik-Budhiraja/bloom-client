// Pages of a long list, fetched as they come into view, so that any part of it can be reached at once.
import { batch, signal } from '@preact/signals'
import type { Item, ItemsResult } from '../api/types'
import { keyFor, store } from './pages'
import { disk } from './storage'

type Fetch = (start: number, limit: number) => Promise<ItemsResult>
export const PAGE = 100

export class PagedItems {
  count = signal<number | null>(null)
  items = signal<Record<number, Item>>({})
  failure = signal<string | null>(null)
  private fetch: Fetch | null = null
  private loading = new Map<number, Promise<void>>()
  private fresh = new Set<number>()
  private generation = 0
  private key = ''

  /** Starts again with a new query. What's on the screen stays until the first page is in, unless there's a copy of the page that's wanted. */
  async reset(name: string, fetch: Fetch) {
    const key = keyFor(name), current = ++this.generation, isSame = this.key === key
    this.fetch = fetch
    this.loading.clear()
    this.fresh.clear()
    let isKnown = isSame
    if (!isSame || this.count.value === null) {
      let saved = store.get<ItemsResult>(key)
      if (!saved && this.count.value === null) { saved = await disk.read<ItemsResult>(key); if (current !== this.generation) return; if (saved) store.set(key, saved, 0) }
      if (saved) { this.show(saved, false); isKnown = true }
    }
    this.key = key
    if (this.count.value !== null && store.get(key) !== undefined && store.age(key) < 60) { for (const at of Object.keys(this.items.value)) this.fresh.add(Math.floor(Number(at) / PAGE)); return }
    try {
      const first = await fetch(0, PAGE)
      if (current !== this.generation) return
      this.failure.value = null
      this.show(first, isSame)
      this.fresh.add(0)
      store.set(key, first)
      disk.write(key, first)
    } catch (error) {
      if (current !== this.generation) return
      // What another question brought isn't the answer to this one.
      batch(() => { if (!isKnown) { this.items.value = {}; this.count.value = null } this.failure.value = (error as Error).message })
    }
  }

  private show(first: ItemsResult, keeps: boolean) {
    const total = Math.max(first.TotalRecordCount ?? 0, first.Items.length)
    batch(() => {
      // The rest of the same list stays where it is until it has been fetched again too.
      const next: Record<number, Item> = keeps && total === this.count.value ? { ...this.items.value } : {}
      first.Items.forEach((item, i) => { next[i] = item })
      this.items.value = next
      this.count.value = total
    })
  }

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
  async needRest() {
    const current = this.generation, count = this.count.value ?? 0
    if (count > 2000) return
    for (let start = PAGE; start < count && current === this.generation; start += PAGE) await this.need(start)
  }
  get loaded(): Item[] { const all = this.items.value; return Object.keys(all).map(Number).sort((a, b) => a - b).map((at) => all[at]) }
}
