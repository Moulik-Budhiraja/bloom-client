import type { ComponentChildren } from 'preact'
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { rowId } from '../api/item'
import type { Item } from '../api/types'
import { canHover } from '../state/device'
import { RATIOS, type Shape } from './art'
import { Card, type CardProps } from './card'
import { metrics } from './metrics'
import { IconButton, RowTitle } from './pieces'
import { useScroller } from './scroll'

interface RowProps<T> { title: ComponentChildren; items: T[]; width: number; /** The place to start at, such as the next episode of a season. */ start?: number; id?: (item: T) => string; card: (item: T, index: number) => CardProps }
/** A titled line of cards that scrolls sideways. */
export function Row<T extends Item = Item>({ title, items, width, start = 0, id = rowId as (item: T) => string, card }: RowProps<T>) {
  const { gap, margin } = metrics.value, step = width + gap, line = useRef<HTMLDivElement>(null)
  const [reach, setReach] = useState({ offset: 0, view: 0 }), length = items.length * step - gap + 2 * margin
  const look = useCallback(() => { const element = line.current; if (element) setReach((old) => (old.offset === element.scrollLeft && old.view === element.clientWidth ? old : { offset: element.scrollLeft, view: element.clientWidth })) }, [])
  useLayoutEffect(() => { const watcher = new ResizeObserver(look); watcher.observe(line.current!); return () => watcher.disconnect() }, [])
  const isFirst = useRef(true)
  useLayoutEffect(() => { if (start > 0 || !isFirst.current) line.current!.scrollLeft = start * step; isFirst.current = false; look() }, [start])
  const page = (direction: 1 | -1) => {
    const count = Math.max(1, Math.floor((reach.view - 2 * margin + gap) / step)), to = Math.round(reach.offset / step) + direction * count
    line.current!.scrollTo({ left: Math.max(0, to * step), behavior: 'smooth' })
  }
  // A show can have a thousand episodes, so only those that are near are made.
  const isLong = items.length > 36, view = reach.view || metrics.value.width
  const from = isLong ? Math.max(0, Math.floor((reach.offset - view) / step)) : 0, to = isLong ? Math.min(items.length, Math.ceil((reach.offset + 2 * view) / step)) : items.length
  const canGoOn = reach.view > 0 && length > reach.view + 4
  return (
    <section class="row">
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
        <div class="track" style={isLong ? { width: length, paddingLeft: margin + from * step } : undefined}>
          {items.slice(from, to).map((item, i) => <Card key={id(item)} {...card(item, from + i)} width={width} />)}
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
  const [room, setRoom] = useState(all.width - 2 * all.margin), [range, setRange] = useState<[number, number]>([0, 40]), [measured, setMeasured] = useState(0)
  const columns = Math.max(1, Math.floor((room + all.gap) / (width + all.gap))), cell = (room - all.gap * (columns - 1)) / columns
  const line = (measured || cell / RATIOS[shape] + 14 + all.body * 2.7) + all.gridSpacing, lines = Math.ceil(count / columns), isLong = count > 80
  const look = useCallback(() => {
    const element = box.current, view = scroller.current
    if (!element || !view) return
    const top = view.getBoundingClientRect().top - element.getBoundingClientRect().top, height = view.clientHeight
    const from = Math.max(0, Math.floor((top - height) / line)), to = Math.min(lines, Math.ceil((top + 2 * height) / line))
    setRange((old) => (old[0] === from && old[1] === to ? old : [from, to]))
  }, [line, lines])
  useLayoutEffect(() => {
    const watcher = new ResizeObserver(() => { const now = box.current?.clientWidth; if (now) setRoom(now); const first = box.current?.querySelector<HTMLElement>('.card'); if (first) setMeasured(first.offsetHeight) })
    watcher.observe(box.current!)
    return () => watcher.disconnect()
  }, [])
  useLayoutEffect(() => { const first = box.current?.querySelector<HTMLElement>('.card'); if (first && Math.abs(first.offsetHeight - measured) > 0.5) setMeasured(first.offsetHeight) })
  useEffect(() => {
    if (!isLong) return
    look()
    const view = scroller.current
    view?.addEventListener('scroll', look, { passive: true })
    addEventListener('resize', look)
    return () => { view?.removeEventListener('scroll', look); removeEventListener('resize', look) }
  }, [look, isLong])
  const from = isLong ? Math.min(range[0], lines) * columns : 0, to = isLong ? Math.min(count, range[1] * columns) : count
  useEffect(() => { if (count) onRange?.(from, to) }, [from, to, count])
  useEffect(() => {
    const view = scroller.current, element = box.current
    if (!goTo?.asked || !view || !element) return
    const top = element.getBoundingClientRect().top - view.getBoundingClientRect().top + view.scrollTop + Math.floor(goTo.index / columns) * line
    view.scrollTo({ top: Math.max(0, top - view.clientHeight / 3), behavior: 'smooth' })
  }, [goTo?.asked])
  const cards = []
  for (let i = from; i < to; i++) { const made = card(i); cards.push(made ? <Card key={id?.(i) ?? made.item.Id} {...made} width={undefined} /> : <div class="card waiting" key={`waiting ${i}`}><span class="picture" style={{ aspectRatio: String(RATIOS[shape]) }} /></div>) }
  return (
    <div class="grid" ref={box} style={isLong ? { height: Math.max(0, lines * line - all.gridSpacing) } : undefined}>
      <div class="cells" style={{ gridTemplateColumns: `repeat(${columns}, minmax(0, 1fr))`, transform: isLong && from ? `translateY(${(from / columns) * line}px)` : undefined }}>{cards}</div>
    </div>
  )
}
