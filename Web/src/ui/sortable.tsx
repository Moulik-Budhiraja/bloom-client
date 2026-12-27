import type { ComponentChildren } from 'preact'
import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { closeMenu } from './menu'

/** How long a finger rests on a row before it can be dragged. The menu of the row opens at the same moment, and goes away again once the finger moves. */
const HOLD = 480, LANDING = 180

interface SortableListProps { label: string; count: number; /** The same for every row. */ height: number; scroller: { current: HTMLElement | null }; id: (index: number) => string | number; row: (index: number) => ComponentChildren; onMove: (from: number, to: number) => void; /** How near to the end of what scrolls a row has to be held for the list to move on. */ edge?: number }
/** A list that's put in another order by dragging its rows, with the mouse or with a finger. Only the rows that are near are made. */
export function SortableList({ label, count, height, scroller, id, row, onMove, edge = 50 }: SortableListProps) {
  const box = useRef<HTMLDivElement>(null), [[first, last], setRange] = useState<[number, number]>([0, 30]), [drag, setDrag] = useState<{ from: number; to: number; isLanding?: boolean } | null>(null)
  const latest = useRef({ count, height, id, onMove, edge })
  latest.current = { count, height, id, onMove, edge }

  useLayoutEffect(() => {
    const view = scroller.current!
    const look = () => {
      const top = view.getBoundingClientRect().top - box.current!.getBoundingClientRect().top, start = Math.max(0, Math.floor((top - view.clientHeight) / height)), end = Math.min(count, Math.ceil((top + 2 * view.clientHeight) / height))
      setRange((old) => (old[0] === start && old[1] === end ? old : [start, end]))
    }
    look()
    view.addEventListener('scroll', look, { passive: true })
    addEventListener('resize', look)
    return () => { view.removeEventListener('scroll', look); removeEventListener('resize', look) }
  }, [count, height])

  useLayoutEffect(() => {
    const list = box.current!, view = scroller.current!
    interface Hold { row: HTMLElement; id: string | number; from: number; to: number; x: number; y: number; nowY: number; top: number; isTouch: boolean; isReady: boolean; isMoving: boolean }
    let hold: Hold | null = null, timer = 0, frame = 0, landing = 0, eatsClick = false

    const start = (target: EventTarget | null, x: number, y: number, isTouch: boolean) => {
      const element = (target as Element).closest<HTMLElement>('[data-at]')
      if (!element || landing) return
      const from = Number(element.dataset.at)
      hold = { row: element, id: latest.current.id(from), from, to: from, x, y, nowY: y, top: view.scrollTop, isTouch, isReady: !isTouch, isMoving: false }
      if (isTouch) timer = window.setTimeout(() => { if (hold) hold.isReady = true }, HOLD)
    }
    const place = () => {
      if (!hold) return
      const { count, height } = latest.current, by = hold.nowY - hold.y + view.scrollTop - hold.top, to = Math.min(count - 1, Math.max(0, Math.round((hold.from * height + by) / height)))
      hold.row.style.setProperty('--by', `${by}px`)
      if (to !== hold.to) { hold.to = to; setDrag({ from: hold.from, to }) }
    }
    /** Near its ends the list moves on by itself, the faster the nearer. */
    const roll = () => {
      if (!hold?.isMoving) return
      const { edge } = latest.current, { top, bottom } = view.getBoundingClientRect(), above = top + edge - hold.nowY, below = hold.nowY - bottom + edge
      if (above > 0 || below > 0) { view.scrollTop += (above > 0 ? -above : below) * 0.25; place() }
      frame = requestAnimationFrame(roll)
    }
    /** Whether the row is being dragged. */
    const move = (x: number, y: number) => {
      if (!hold) return false
      hold.nowY = y
      if (!hold.isMoving) {
        if (Math.hypot(x - hold.x, y - hold.y) < (hold.isTouch ? 9 : 5)) return false
        if (!hold.isReady) { forget(); return false }
        hold.isMoving = true
        // The first bit was only to tell a drag from a click.
        hold.y = y
        closeMenu()
        setDrag({ from: hold.from, to: hold.from })
        frame = requestAnimationFrame(roll)
      }
      place()
      return true
    }
    const forget = () => { clearTimeout(timer); cancelAnimationFrame(frame); hold = null }
    /** The row settles in its place, and only then the list is really in the new order. */
    const end = (isKept: boolean) => {
      const now = hold
      forget()
      if (!now?.isMoving) return
      eatsClick = !now.isTouch
      setTimeout(() => { eatsClick = false })
      const to = isKept ? now.to : now.from
      now.row.style.setProperty('--by', `${(to - now.from) * latest.current.height}px`)
      setDrag({ from: now.from, to, isLanding: true })
      landing = window.setTimeout(() => {
        landing = 0
        now.row.style.removeProperty('--by')
        setDrag(null)
        if (to !== now.from && latest.current.id(now.from) === now.id) latest.current.onMove(now.from, to)
      }, LANDING)
    }

    const pressed = (event: PointerEvent) => { if (event.pointerType !== 'touch' && event.button === 0) start(event.target, event.clientX, event.clientY, false) }
    const moved = (event: PointerEvent) => { if (hold && !hold.isTouch) move(event.clientX, event.clientY) }
    const released = () => { if (hold && !hold.isTouch) end(true) }
    const clicked = (event: Event) => { if (eatsClick) { event.preventDefault(); event.stopPropagation() } }
    const touched = (event: TouchEvent) => { if (event.touches.length > 1) { end(false); forget() } else start(event.target, event.touches[0].clientX, event.touches[0].clientY, true) }
    // The page would scroll along otherwise.
    const slid = (event: TouchEvent) => { const isReady = hold?.isReady; if ((move(event.touches[0].clientX, event.touches[0].clientY) || isReady) && event.cancelable) event.preventDefault() }
    const lifted = (event: TouchEvent) => { if (hold?.isMoving && event.cancelable) event.preventDefault(); end(true) }
    const lost = () => end(false)
    const typed = (event: KeyboardEvent) => { if (event.key === 'Escape' && hold?.isMoving) { event.preventDefault(); event.stopPropagation(); end(false) } }
    list.addEventListener('pointerdown', pressed)
    addEventListener('pointermove', moved)
    addEventListener('pointerup', released)
    addEventListener('blur', lost)
    addEventListener('keydown', typed, true)
    list.addEventListener('click', clicked, true)
    list.addEventListener('touchstart', touched, { passive: true })
    list.addEventListener('touchmove', slid, { passive: false })
    list.addEventListener('touchend', lifted)
    list.addEventListener('touchcancel', lost)
    return () => { forget(); clearTimeout(landing); removeEventListener('pointermove', moved); removeEventListener('pointerup', released); removeEventListener('blur', lost); removeEventListener('keydown', typed, true) }
  }, [])

  /** The same with the keyboard: the row that has the focus goes up or down with Option and an arrow. */
  const step = (event: KeyboardEvent) => {
    if (!event.altKey || (event.key !== 'ArrowUp' && event.key !== 'ArrowDown')) return
    const from = Number((event.target as Element).closest<HTMLElement>('[data-at]')?.dataset.at), to = from + (event.key === 'ArrowUp' ? -1 : 1)
    event.preventDefault()
    if (Number.isNaN(from) || to < 0 || to >= count) return
    onMove(from, to)
    requestAnimationFrame(() => box.current?.querySelector<HTMLElement>(`[data-at="${to}"] button`)?.focus())
  }

  const places: number[] = []
  for (let i = first; i < Math.min(count, last); i++) places.push(i)
  if (drag && drag.from < count && !places.includes(drag.from)) places.push(drag.from)
  const shift = (i: number) => (!drag || i === drag.from ? 0 : i > drag.from && i <= drag.to ? -height : i < drag.from && i >= drag.to ? height : 0)
  return (
    <div class={`sortable ${drag ? 'sorting' : ''} ${drag?.isLanding ? 'landing' : ''}`} ref={box} role="list" aria-label={label} style={{ height: count * height }} onKeyDown={step}>
      {places.map((i) => <div key={id(i)} data-at={i} role="listitem" aria-keyshortcuts="Alt+ArrowUp Alt+ArrowDown" class={i === drag?.from ? 'lifted' : ''} style={{ top: i * height, height, transform: shift(i) ? `translateY(${shift(i)}px)` : undefined }}>{row(i)}</div>)}
    </div>
  )
}
