import { useContext, useEffect, useRef, useState } from 'preact/hooks'
import type { Client } from '../api/client'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { go } from '../state/app'
import { categoryId, categorySources, isTaste, type Category } from '../state/categories'
import { Discovery, plan, type Filter } from '../state/discovery'
import { useIsActive, useLoaded, usePageTitle } from '../state/pages'
import { hashOf, memoryOf, remember } from '../state/router'
import { outsideCollection, related } from '../state/related'
import { pathFor, seerrUser } from '../state/seerr'
import { isAvoided, isDismissed, likes, tasteRevision, tasteSimilar } from '../state/taste'
import { shapeOf } from '../ui/art'
import { cardWidth, metrics } from '../ui/metrics'
import { EmptyMessage, PageTitle, Spinner, TextOption } from '../ui/pieces'
import { CardGrid, Row, RowLink } from '../ui/rows'
import { KeyContext, PageScroll, useScroller } from '../ui/scroll'
import { TasteButtons, TasteRow } from './taste'

/** Recheck the bottom after a short or empty batch, even if the user hasn't had to scroll. */
function More({ load, failure, paused }: { load: () => void; failure?: string; paused: boolean }) {
  const end = useRef<HTMLDivElement>(null), scroller = useScroller(), active = useIsActive()
  useEffect(() => {
    if (!active || failure || paused) return
    const watcher = new IntersectionObserver((rows) => {
      if (rows.some((row) => row.isIntersecting)) { watcher.disconnect(); load() }
    }, { root: scroller.current, rootMargin: '120% 0px' })
    watcher.observe(end.current!)
    return () => watcher.disconnect()
  }, [active, failure, paused, load])
  return <div class="explore-more" ref={end}>{failure ? <EmptyMessage text={failure} button="Try again" onClick={load} /> : paused ? <TextOption title="Load more" onClick={load} /> : <Spinner />}</div>
}

interface Shelf { category: Category; items: Item[] }
// The route keeps the category that was opened. A different account or a pasted link starts fresh.
const firstRow = new WeakMap<Category, { owner: Client; items: Item[] }>()
export function Explore() {
  const owner = client.value!, { poster } = metrics.value
  const refused = useRef(new Map<Category, number>()).current
  const [paused, pause] = useState(false)
  const [rows, setRows] = useState<Shelf[]>([]), [failure, fail] = useState(''), [done, finish] = useState(false)
  const state = useRef<{ busy: boolean; plan?: Category[]; seen: Set<string>; disposed: boolean }>({ busy: false, seen: new Set(), disposed: false }).current
  useEffect(() => () => { state.disposed = true }, [])
  async function more() {
    if (state.busy || state.disposed) return
    state.busy = true
    fail('')
    try {
      state.plan ??= await plan(owner)
      // A restricted catalog can return the same few titles for every row.
      for (let attempt = 0; attempt < 3 && state.plan.length && !state.disposed; attempt++) {
        const next = state.plan.slice(0, 3)
        const batch = await Promise.allSettled(next.map((category) => new Discovery(owner, category).next()))
        if (state.disposed) return
        if (batch.every((one) => one.status === 'rejected')) throw batch[0].reason
        state.plan.splice(0, next.length)
        const fresh: Shelf[] = []
        batch.forEach((result, i) => {
          if (result.status !== 'fulfilled') {
            const count = (refused.get(next[i]) ?? 0) + 1
            refused.set(next[i], count)
            if (count < 3) state.plan!.push(next[i])
            return
          }
          const items = result.value.filter((one) => !state.seen.has(one.Id)).slice(0, 20)
          if (!items.length || likes(next[i]) === false) return
          items.forEach((one) => state.seen.add(one.Id))
          fresh.push({ category: next[i], items })
        })
        if (fresh.length) { pause(false); setRows((old) => [...old, ...fresh]); break }
        if (attempt === 2) pause(true)
      }
      finish(!state.plan.length)
    } catch (error) { if (!state.disposed) fail((error as Error).message) }
    finally { state.busy = false }
  }
  const shown = rows.flatMap(({ category, items }) => {
    const remaining = items.filter((one) => !isDismissed(one) && (!['forYou', 'because'].includes(category.kind) || !isAvoided(one)))
    if (!remaining.length || likes(category) === false) return []
    const to = { page: 'category', category: { ...category } } as const, href = hashOf(to), visit = () => { firstRow.set(to.category, { owner, items: remaining }); go(to) }
    return [<Row key={categoryId(category)} title={<RowLink text={category.name} href={href} onClick={visit} />} items={remaining} width={poster} card={(item) => ({ item, shape: 'poster' })} more={visit} />]
  })
  return <>
    {shown[0]}
    <TasteRow />
    {shown.slice(1)}
    {!done && <More paused={paused} load={more} failure={failure} />}
    {done && !shown.length && <div class="inset-x"><EmptyMessage text="No recommendations right now." /></div>}
  </>
}

export function CategoryPage({ category }: { category: Category }) {
  usePageTitle(category.name)
  const key = useContext(KeyContext), [filter, choose] = useState((memoryOf(key).tab ?? 'All') as Filter)
  const owner = client.value!, user = seerrUser.value
  const [cache] = useState(() => new Map<Filter, CategoryState>())
  let state = cache.get(filter)
  if (!state || state.owner !== owner || state.connected !== !!user) {
    const seed = firstRow.get(category)
    const items = seed?.owner === owner && user ? seed.items.filter((item) => filter === 'All' || item.Type === (filter === 'Movies' ? 'Movie' : 'Series')) : []
    state = { owner, connected: !!user, feed: new Discovery(owner, category, filter), items, empty: 0, failure: '' }
    cache.set(filter, state)
  }
  const offsets = useRef(new Map<Filter, number>()).current
  const sources = categorySources(category), both = sources.length > 1 || sources.some((source) => !source.type)
  const change = (to: Filter) => {
    if (filter === to) return
    offsets.set(filter, memoryOf(key).top ?? 0)
    remember(key, { tab: to, top: offsets.get(to) ?? 0 })
    choose(to)
  }
  return <PageScroll key={filter}>
    <div class="inset-x">
      <header class="category-head">
        <PageTitle text={category.name} />
        {both && <div role="group" aria-label="Show">{(['All', 'Movies', 'Shows'] as const).map((option) =>
          <TextOption key={option} title={option} isOn={filter === option} onClick={() => change(option)} />)}</div>}
        {isTaste(category) && <div class="category-vote"><TasteButtons category={category} /></div>}
      </header>
      <CategoryGrid state={state} />
    </div>
  </PageScroll>
}

interface CategoryState {
  owner: Client
  connected: boolean
  feed: Discovery
  items: Item[]
  empty: number
  failure: string
  pending?: Promise<void>
}

async function append(state: CategoryState) {
  try {
    const seen = new Set(state.items.map((item) => item.Id))
    const next = (await state.feed.next()).filter((item) => !seen.has(item.Id))
    state.empty = next.length ? 0 : state.empty + 1
    state.items.push(...next)
  } catch (error) { state.failure = (error as Error).message }
  finally { state.pending = undefined }
}

function CategoryGrid({ state }: { state: CategoryState }) {
  const [, update] = useState(0)
  const more = async () => {
    if (state.failure) { state.failure = ''; update((n) => n + 1) }
    await (state.pending ??= append(state))
    update((n) => n + 1)
  }
  const shown = state.items.filter((item) => !isDismissed(item))
  return <>
    {!!shown.length && <CardGrid count={shown.length} width={metrics.value.poster} shape="poster" card={(i) => ({ item: shown[i], shape: 'poster' })} />}
    {!state.feed.done ? <More paused={state.empty >= 3} load={more} failure={state.failure} /> : !shown.length && <EmptyMessage text="No titles found." />}
  </>
}

export function Related({ item, similar }: { item: Item; similar: Item[] }) {
  const connected = !!seerrUser.value, catalog = item.Type === 'Movie' || item.Type === 'Series'
  // A slow Seerr connection must not leave the row empty while the library can answer.
  const local = useLoaded(catalog && !item.Seerr ? {
    key: 'related/local/' + item.Id,
    fetch: (from) => tasteSimilar(from, item),
  } : null)
  const mixed = useLoaded(catalog && connected ? {
    key: 'related/mixed/' + item.Id,
    fetch: (from) => related(from, item),
  } : null, { depends: String(tasteRevision.value), age: 14 * 86400 })
  const parts = mixed.value?.parts ?? [], width = metrics.value.poster
  const items = outsideCollection(item, parts, mixed.value?.items.length ? mixed.value.items : local.value ?? similar)
  const shape = items.length ? shapeOf(items[0]) : 'poster'
  return <>
    {!!parts.length && <Row title={item.Seerr?.collection?.name || 'Collection'} items={parts} width={width} card={(one) => {
      const isCurrent = pathFor(one) === pathFor(item)
      return { item: one, width, shape: 'poster', isCurrent, action: isCurrent ? () => {} : undefined }
    }} />}
    {!!items.length && <Row title="More like this" width={cardWidth(shape)} items={items} card={(one) => ({ item: one, shape })} />}
  </>
}
