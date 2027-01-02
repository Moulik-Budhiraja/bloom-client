import { useContext, useEffect, useRef, useState } from 'preact/hooks'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { go } from '../state/app'
import { categoryId, categorySources, isTaste, type Category } from '../state/categories'
import { Discovery, owned, plan, together, type Filter } from '../state/discovery'
import { useIsActive, useLoaded, usePageTitle } from '../state/pages'
import { hashOf, memoryOf, remember } from '../state/router'
import { seerrUser, similarSeerr } from '../state/seerr'
import { isAvoided, isDismissed, likes, tasteCatalog, tasteRevision, tasteSimilar } from '../state/taste'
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
export function Explore() {
  const owner = client.value!, { poster } = metrics.value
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
          if (result.status !== 'fulfilled') return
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
    const to = { page: 'category', category } as const, href = hashOf(to), visit = () => go(to)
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
  const sources = categorySources(category), both = sources.length > 1 || sources.some((source) => !source.type)
  return <PageScroll>
    <div class="inset-x">
      <header class="category-head">
        <PageTitle text={category.name} />
        {both && <div role="group" aria-label="Show">{(['All', 'Movies', 'Shows'] as const).map((option) =>
          <TextOption key={option} title={option} isOn={filter === option} onClick={() => { remember(key, { tab: option }); choose(option) }} />)}</div>}
        {isTaste(category) && <div class="category-vote"><TasteButtons category={category} /></div>}
      </header>
      <CategoryGrid key={filter + String(!!seerrUser.value) + client.value?.base} category={category} filter={filter} />
    </div>
  </PageScroll>
}

function CategoryGrid({ category, filter }: { category: Category; filter: Filter }) {
  const owner = client.value!, [feed] = useState(() => new Discovery(owner, category, filter))
  const [empty, setEmpty] = useState(0)
  const busy = useRef(false), [failure, fail] = useState(''), [items, set] = useState<Item[]>([])
  const more = async () => {
    if (busy.current) return
    busy.current = true
    fail('')
    try { const next = await feed.next(); setEmpty(next.length ? 0 : empty + 1); set((old) => [...old, ...next]) }
    catch (error) { fail((error as Error).message) }
    finally { busy.current = false }
  }
  const shown = items.filter((item) => !isDismissed(item))
  return <>
    {!!shown.length && <CardGrid count={shown.length} width={metrics.value.poster} shape="poster" card={(i) => ({ item: shown[i], shape: 'poster' })} />}
    {!feed.done ? <More paused={empty >= 3} load={more} failure={failure} /> : !shown.length && <EmptyMessage text="No titles found." />}
  </>
}

export function Related({ item, similar }: { item: Item; similar: Item[] }) {
  const connected = !!seerrUser.value
  const { value } = useLoaded<Item[]>(['Movie', 'Series'].includes(item.Type ?? '') ? {
    key: `related/${item.Id}/${connected}`,
    fetch: async (from) => {
      const [mine, beyond, catalog] = await Promise.all([
        item.Seerr ? [] : tasteSimilar(from, item).catch(() => []),
        connected ? similarSeerr(item).catch(() => []) : [],
        connected ? tasteCatalog(from).catch(() => []) : [],
      ])
      return together(mine, beyond.map(owned(catalog)))
    },
  } : null, { depends: String(tasteRevision.value) })
  const items = together(value ?? [], similar).filter((one) => one.Id !== item.Id && !isDismissed(one)).slice(0, 30)
  if (!items.length) return null
  const shape = shapeOf(items[0])
  return <Row title="More like this" width={cardWidth(shape)} items={items} card={(one) => ({ item: one, shape })} />
}
