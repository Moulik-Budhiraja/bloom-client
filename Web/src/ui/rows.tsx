import type { ComponentChildren, VNode } from 'preact'
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { rowId } from '../api/item'
import type { Item } from '../api/types'
import { canHover } from '../state/device'
import { ahead } from './ahead'
import { RATIOS, shapeOf, type Shape } from './art'
import { Card, showsWords, type CardProps } from './card'
import { inTurn, whenSeen } from './in-turn'
import { metrics } from './metrics'
import { IconButton, RowTitle } from './pieces'
import { useScroller } from './scroll'

interface RowProps<T> { more?: () => void; title: ComponentChildren; items: T[]; width: number; /** The place to start at, such as the next episode of a season. */ start?: number; id?: (item: T) => string; card: (item: T, index: number) => CardProps }
/** How high a card will be, give or take a few dots. */
const heightOf = (card: CardProps, width: number) => width / RATIOS[card.shape ?? shapeOf(card.item)] + (showsWords(card) ? 14 + metrics.peek().body * (card.overview == null ? 2.7 : 6) : 0)

/** Makes cards, and hands out the ones from last time where nothing about them changed. A page draws itself several times while it opens, and its cards are nearly all of the work. */
function useCards(): (key: string, card: CardProps, width?: number) => VNode {
  const kept = useRef(new Map<string, { card: CardProps; made: VNode }>()).current
  return (key, card, width) => {
    const next = { ...card, width }, old = kept.get(key)
    if (old && isSame(old.card, next)) return old.made
    const made = <Card key={key} {...next} />
    kept.set(key, { card: next, made })
    return made
  }
}
const isSame = (one: CardProps, other: CardProps) => { const names = Object.keys(one) as (keyof CardProps)[]; return names.length === Object.keys(other).length && names.every((name) => one[name] === other[name]) }

/** A titled line of cards that scrolls sideways. A page can have hundreds of them, so it opens with those that are on the screen, and the rest are made after that. */
export function Row<T extends Item = Item>({ title, items, width, more, start = 0, id = rowId as (item: T) => string, card }: RowProps<T>) {
  const { gap, margin } = metrics.value, step = width + gap, line = useRef<HTMLDivElement>(null)
  const [reach, setReach] = useState({ offset: 0, view: 0 }), length = (items.length + (more ? 1 : 0)) * step - gap + 2 * margin
  const look = useCallback(() => { const element = line.current; if (element) setReach((old) => (old.offset === element.scrollLeft && old.view === element.clientWidth ? old : { offset: element.scrollLeft, view: element.clientWidth })) }, [])
  useLayoutEffect(() => { const watcher = new ResizeObserver(look); watcher.observe(line.current!); return () => watcher.disconnect() }, [])
  // The browser itself only fetches a picture once it's on the screen, as every row and page scrolls by itself.
  const row = useRef<HTMLElement>(null), scroller = useScroller(), [isNear, setNear] = useState(false), [isSeen, setSeen] = useState(false), [isWhole, setWhole] = useState(false)
  useLayoutEffect(() => whenSeen(row.current!, () => setSeen(true)), [])
  useEffect(() => (isWhole ? undefined : inTurn(() => setWhole(true), isNear)), [isNear, isWhole])
  useEffect(() => {
    const watcher = new IntersectionObserver((all) => { if (all.some((one) => one.isIntersecting)) { setNear(true); watcher.disconnect() } }, { root: scroller.current, rootMargin: '80% 0px' })
    watcher.observe(row.current!)
    return () => watcher.disconnect()
  }, [])
  const isFirst = useRef(true)
  useLayoutEffect(() => { if (start > 0 || !isFirst.current) line.current!.scrollLeft = start * step; isFirst.current = false; look() }, [start])
  const page = (direction: 1 | -1) => {
    const count = Math.max(1, Math.floor((reach.view - 2 * margin + gap) / step)), to = Math.round(reach.offset / step) + direction * count
    line.current!.scrollTo({ left: Math.max(0, to * step), behavior: 'smooth' })
  }
  // A show can have a thousand episodes, so of those only the ones that are near are ever made.
  const view = reach.view || metrics.value.width, room = isWhole ? view : 0, isPart = !isWhole || items.length > 36
  const from = isPart ? Math.max(0, Math.floor((reach.offset - room) / step)) : 0, to = !isPart ? items.length : isSeen || isWhole ? Math.min(items.length, Math.ceil((reach.offset + view + room) / step)) : from
  // Which screenful of the line is seen.
  const stand = Math.floor(reach.offset / view)
  useEffect(() => { if (isNear) ahead.near(items.slice(Math.max(0, Math.floor((stand - 1) * view / step)), Math.ceil((stand + 2.5) * view / step)).map((item, i) => ({ width, ...card(item, i) }))) }, [isNear, stand, items, width])
  const canGoOn = reach.view > 0 && length > reach.view + 4, make = useCards()
  return (
    <section class="row" ref={row}>
      <header>
        {typeof title === 'string' ? <RowTitle text={title} /> : title}
        {canHover && canGoOn && (
          <span class="turn">
            <IconButton icon="back" label="Back" size={20} box={34} isDisabled={reach.offset <= 4} onClick={() => page(-1)} />
            <IconButton icon="forward" label="Forward" size={20} box={34} isDisabled={reach.offset + reach.view >= length - 4} onClick={() => page(1)} />
          </span>
        )}
      </header>
      <div class="line-of-cards" ref={line} onScroll={look} style={{ scrollPaddingInline: margin }}>
        <div class="track" style={isPart ? { width: length, paddingLeft: margin + from * step, minHeight: to > from || !items.length ? undefined : heightOf(card(items[0], 0), width) } : undefined}>
          {items.slice(from, to).map((item, i) => make(id(item), card(item, from + i), width))}
          {more && items.length > 0 && to === items.length && <button class="see-more" style={{ width, aspectRatio: String(RATIOS[card(items[0], 0).shape ?? shapeOf(items[0])]) }} onClick={more}><span aria-hidden="true">→</span>See more</button>}
        </div>
      </div>
    </section>
  )
}

/** A title that leads somewhere. */
export const RowLink = ({ text, href, onClick }: { text: string; href?: string; onClick: () => void }) => <a class="row-link" href={href} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); onClick() }}><RowTitle text={text} /></a>

interface GridProps { count: number; width: number; shape: Shape; id?: (index: number) => string; /** The card at a place, or nothing while it's on its way. */ card: (index: number) => CardProps | null; /** Tells which places are about to be seen. */ onRange?: (from: number, to: number) => void; /** A place that should come into view. */ goTo?: { index: number; asked: number } }
/** A grid of cards that fills the page. A long one only has the rows that are near. */
export function CardGrid({ count, width, shape, id, card, onRange, goTo }: GridProps) {
  const all = metrics.value, box = useRef<HTMLDivElement>(null), scroller = useScroller()
  const [room, setRoom] = useState(all.width - 2 * all.margin), [measured, setMeasured] = useState(0), [isWhole, setWhole] = useState(false)
  const columns = Math.max(1, Math.floor((room + all.gap) / (width + all.gap))), cell = (room - all.gap * (columns - 1)) / columns
  const line = (measured || cell / RATIOS[shape] + 14 + all.body * 2.7) + all.gridSpacing, lines = Math.ceil(count / columns), isLong = count > 80
  // It opens with what's on the screen, like the rows do.
  const [range, setRange] = useState<[number, number]>(() => [0, Math.ceil(all.height / line)]), isPart = isLong || !isWhole
  useEffect(() => (isWhole ? undefined : inTurn(() => setWhole(true), true)), [isWhole])
  const look = useCallback((extra: number) => {
    const element = box.current, view = scroller.current
    if (!element || !view) return
    const top = view.getBoundingClientRect().top - element.getBoundingClientRect().top, height = view.clientHeight
    const from = Math.max(0, Math.floor((top - extra * height) / line)), to = Math.max(1, Math.ceil((top + (1 + extra) * height) / line))
    setRange((old) => (old[0] === from && old[1] === to ? old : [from, to]))
  }, [line])
  // A page that's gone back to is already scrolled when it's first drawn.
  useLayoutEffect(() => whenSeen(box.current!, () => look(0)), [])
  useLayoutEffect(() => {
    const watcher = new ResizeObserver(() => { const now = box.current?.clientWidth; if (now) setRoom(now); const first = box.current?.querySelector<HTMLElement>('.card'); if (first) setMeasured(first.offsetHeight) })
    watcher.observe(box.current!)
    return () => watcher.disconnect()
  }, [])
  useLayoutEffect(() => { const first = box.current?.querySelector<HTMLElement>('.card'); if (first && Math.abs(first.offsetHeight - measured) > 0.5) setMeasured(first.offsetHeight) })
  useEffect(() => {
    if (!isPart) return
    const view = scroller.current, again = () => look(isWhole ? 1 : 0)
    again()
    view?.addEventListener('scroll', again, { passive: true })
    addEventListener('resize', again)
    return () => { view?.removeEventListener('scroll', again); removeEventListener('resize', again) }
  }, [look, isPart, isWhole])
  // After the window got wider there can be fewer lines than it was scrolled to.
  const from = isPart ? Math.min(range[0], Math.max(0, lines - 1)) * columns : 0, to = isPart ? Math.min(count, range[1] * columns) : count
  useEffect(() => { if (count) onRange?.(from, to) }, [from, to, count])
  useEffect(() => {
    const view = scroller.current, element = box.current
    if (!goTo?.asked || !view || !element) return
    const top = element.getBoundingClientRect().top - view.getBoundingClientRect().top + view.scrollTop + Math.floor(goTo.index / columns) * line
    view.scrollTo({ top: Math.max(0, top - view.clientHeight / 3), behavior: 'smooth' })
  }, [goTo?.asked])
  const known = from < to ? card(from)?.item.Id : undefined
  useEffect(() => { ahead.near(Array.from({ length: to - from }, (_, i) => card(from + i)).filter((one) => one !== null)) }, [from, to, known])
  const cards = [], make = useCards()
  for (let i = from; i < to; i++) { const made = card(i); cards.push(made ? make(id?.(i) ?? made.item.Id, made) : <div class="card waiting" key={`waiting ${i}`}><span class="picture" style={{ aspectRatio: String(RATIOS[shape]) }} /></div>) }
  return (
    <div class="grid" ref={box} style={isPart ? { height: Math.max(0, lines * line - all.gridSpacing) } : undefined}>
      <div class="cells" style={{ gridTemplateColumns: `repeat(${columns}, minmax(0, 1fr))`, transform: isPart && from ? `translateY(${(from / columns) * line}px)` : undefined }}>{cards}</div>
    </div>
  )
}
