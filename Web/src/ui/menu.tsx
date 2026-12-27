// The one menu of the app: under the icons in the bar, and wherever something is clicked with the right button.
import { signal } from '@preact/signals'
import { useEffect, useId, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { canHover } from '../state/device'
import type { Action } from '../state/app'
import { Icon } from './icons'

export interface Entry { id?: string; title: string; isOn?: boolean; /** Nothing for a line that can only be read. */ run?: () => void; children?: Entry[] }
/** Lines that belong together, set apart from the next ones. */
export interface Part { title?: string; entries: Entry[] }
interface Open { key: number; parts: Part[]; anchor: DOMRect; isEnd: boolean; owner?: Element | null; label: string }

export const menu = signal<Open | null>(null)

/** A press beside an open menu only closes it, and what's under it doesn't hear of it. */
function swallowClick() {
  let timer = 0
  const over = () => { clearTimeout(timer); for (const [name, run] of all) removeEventListener(name, run, true) }
  const all: [string, (event: Event) => void][] = [['click', (event) => { event.preventDefault(); event.stopPropagation(); over() }], ['pointerdown', over], ['pointercancel', over], ['pointerup', () => { timer = window.setTimeout(over, 400) }]]
  for (const [name, run] of all) addEventListener(name, run, true)
}
let keys = 0, closedAt = 0, closedOwner: Element | null = null

export function closeMenu(returnsFocus = false) {
  const now = menu.peek()
  if (!now) return
  closedAt = performance.now()
  // Choosing an item or pressing Escape already finished the press. The next click can reopen at once.
  closedOwner = returnsFocus ? null : now.owner ?? null
  menu.value = null
  if (returnsFocus && now.owner instanceof HTMLElement) now.owner.focus({ preventScroll: true })
}

interface OpenOptions { label?: string; /** Lines up with the right edge of what it belongs to. */ isEnd?: boolean; /** What it goes on with once the server has answered. */ later?: () => Promise<Part[]> }
/** Opens under something that was clicked, or closes when it was open there already. */
export function openUnder(owner: Element, parts: Part[], { label = 'Menu', isEnd = false, later }: OpenOptions = {}) {
  if (menu.peek()?.owner === owner) return closeMenu()
  // The press that closed it is the first half of this click.
  if (closedOwner === owner && performance.now() - closedAt < 300) { closedOwner = null; return }
  present({ parts, anchor: owner.getBoundingClientRect(), isEnd, owner, label }, later)
}
export function openAt(x: number, y: number, parts: Part[], label = 'Menu') { if (parts.some((part) => part.entries.length)) present({ parts, anchor: new DOMRect(x, y, 0, 0), isEnd: false, label }) }

function present(made: Omit<Open, 'key'>, later?: () => Promise<Part[]>) {
  const key = ++keys
  menu.value = { ...made, key }
  later?.().then((parts) => { if (menu.peek()?.key === key) menu.value = { ...menu.peek()!, parts: filled(menu.peek()!.parts, parts) } }, () => {})
}

const idOf = (entry: Entry) => entry.id ?? entry.title
/** Nothing in an open menu moves away from under a finger: what's new goes to the end, and what's gone keeps its place but can't be picked anymore. */
export function filled(old: Part[], next: Part[]): Part[] {
  if (old.length !== next.length) return next
  return next.map((part, i) => {
    if (!part.entries.some((entry) => entry.run)) return part
    const known = old[i].entries.filter((entry) => entry.run)
    return {
      title: part.title,
      entries: [...known.map((entry) => part.entries.find((one) => idOf(one) === idOf(entry)) ?? { id: idOf(entry), title: entry.title }), ...part.entries.filter((entry) => !known.some((one) => idOf(one) === idOf(entry)))],
    }
  })
}

export const partOf = (actions: Action[]): Part => ({ entries: actions.map((one) => ({ title: one.title, isOn: one.isOn, run: one.run, children: one.children as Entry[] | undefined })) })

export function MenuLayer() {
  const now = menu.value
  useEffect(() => {
    if (!now) return
    const away = (event: Event) => {
      const target = event.target as Element
      if (target.closest?.('.menu')) return
      // A neighbouring row can still be scrolling the choice just made into view.
      if (event.type === 'scroll' && now.owner && target.matches?.('.fading') && !target.contains(now.owner)) return
      closeMenu()
      // The other icons in the bar open their own menu right away.
      if (event.type === 'pointerdown' && (event as PointerEvent).button === 0 && !target.closest?.('[aria-haspopup]')) swallowClick()
    }
    const gone = () => closeMenu()
    addEventListener('pointerdown', away, true)
    addEventListener('scroll', away, true)
    addEventListener('resize', gone)
    addEventListener('blur', gone)
    addEventListener('popstate', gone)
    return () => { removeEventListener('pointerdown', away, true); removeEventListener('scroll', away, true); removeEventListener('resize', gone); removeEventListener('blur', gone); removeEventListener('popstate', gone) }
  }, [now?.key])
  return now ? <Panel key={now.key} open={now} /> : null
}

function Panel({ open }: { open: Open }) {
  const [path, setPath] = useState<Entry | null>(null), [at, setAt] = useState<number | null>(null)
  const element = useRef<HTMLDivElement>(null)
  const child = path && open.parts.flatMap((part) => part.entries).find((entry) => idOf(entry) === idOf(path))
  // A narrow window has no room beside the menu, so the lines take each other's place.
  const isNarrow = innerWidth < 640 || !canHover
  useEffect(() => { element.current?.focus({ preventScroll: true }) }, [])
  const parts: Part[] = isNarrow && child?.children ? [{ entries: [{ id: 'back', title: child.title, run: () => setPath(null) }] }, { entries: child.children }] : open.parts
  return (
    <>
      <List
        key={isNarrow && child ? 'child' : 'root'} parts={parts} place={open.anchor} isEnd={open.isEnd} isUnder={!!open.owner} label={open.label} reference={element} hasBack={isNarrow && !!child}
        opened={isNarrow ? null : at} choose={(entry, box, index) => { if (!entry.children) return pick(entry); setPath(entry); setAt(index); side = box }}
        hover={(entry, box, index) => { if (isNarrow) return; if (entry.children) { setPath(entry); setAt(index); side = box } else if (path) { setPath(null); setAt(null) } }} left={() => { setPath(null); setAt(null) }}
      />
      {!isNarrow && child?.children && side && <List parts={[{ entries: child.children }]} place={side} isEnd={false} isUnder={false} isBeside label={child.title} choose={pick} left={() => { setPath(null); setAt(null); element.current?.focus() }} takesFocus={keyboard} />}
    </>
  )
}
let side: DOMRect | null = null, keyboard = false
const pick = (entry: Entry) => { if (!entry.run || idOf(entry) === 'back') { entry.run?.(); return } closeMenu(true); entry.run() }

interface ListProps {
  parts: Part[]; place: DOMRect; isEnd: boolean; isUnder: boolean; isBeside?: boolean; label: string; hasBack?: boolean; reference?: { current: HTMLDivElement | null }; opened?: number | null; takesFocus?: boolean
  choose: (entry: Entry, box: DOMRect, index: number) => void; hover?: (entry: Entry, box: DOMRect, index: number) => void; left: () => void
}
function List({ parts, place, isEnd, isUnder, isBeside, label, hasBack, reference, opened, takesFocus, choose, hover, left }: ListProps) {
  const own = useRef<HTMLDivElement>(null), box = reference ?? own
  const [active, setActive] = useState(takesFocus ? 0 : -1)
  const entries = parts.flatMap((part) => part.entries), hasMarks = entries.some((entry) => entry.isOn), typed = useRef({ text: '', at: 0 })
  // Stays inside the window, on the side with the most room.
  useLayoutEffect(() => {
    const element = box.current!, width = element.offsetWidth, height = element.offsetHeight, edge = 8
    let x = isBeside ? place.right - 2 : isEnd ? place.right - width : place.left, y = isUnder ? place.bottom + 4 : isBeside ? place.top - 6 : place.top
    if (x + width > innerWidth - edge) x = isBeside ? place.left - width + 2 : innerWidth - width - edge
    if (y + height > innerHeight - edge) y = isUnder && place.top - height - 4 > edge ? place.top - height - 4 : innerHeight - height - edge
    element.style.left = `${Math.max(edge, x)}px`
    element.style.top = `${Math.max(edge, y)}px`
  }, [parts, place])
  useEffect(() => { if (takesFocus) box.current?.focus({ preventScroll: true }) }, [])
  const id = useId()
  const row = (index: number) => box.current?.querySelectorAll<HTMLElement>('.line')[index]
  const move = (by: number) => {
    for (let i = 1; i <= entries.length; i++) { const to = (active + by * i + entries.length * 2 + (active < 0 && by < 0 ? 1 : 0)) % entries.length; if (entries[to].run || entries[to].children) { setActive(to); row(to)?.scrollIntoView({ block: 'nearest' }); return } }
  }
  const onKeyDown = (event: KeyboardEvent) => {
    keyboard = true
    const now = entries[active]
    if (event.key === 'ArrowDown') move(1)
    else if (event.key === 'ArrowUp') move(-1)
    else if (event.key === 'Home' || event.key === 'End') { setActive(event.key === 'Home' ? 0 : entries.length - 1) }
    else if ((event.key === 'Enter' || event.key === ' ' || (event.key === 'ArrowRight' && now?.children)) && now) choose(now, row(active)!.getBoundingClientRect(), active)
    else if (event.key === 'ArrowLeft' && (isBeside || hasBack)) left()
    else if (event.key === 'Escape') { if (isBeside || hasBack) left(); else closeMenu(true) }
    else if (event.key === 'Tab') closeMenu(true)
    else if (event.key.length === 1 && !event.metaKey && !event.ctrlKey) {
      const last = typed.current
      last.text = performance.now() - last.at < 700 ? last.text + event.key.toLowerCase() : event.key.toLowerCase()
      last.at = performance.now()
      const found = entries.findIndex((entry) => (entry.run || entry.children) && entry.title.toLowerCase().startsWith(last.text))
      if (found >= 0) { setActive(found); row(found)?.scrollIntoView({ block: 'nearest' }) }
    } else return
    event.preventDefault()
    event.stopPropagation()
  }
  let index = -1
  return (
    <div class="menu" ref={box} role="menu" aria-label={label} aria-activedescendant={active >= 0 ? `${id}-${active}` : undefined} tabIndex={-1} onKeyDown={onKeyDown} onContextMenu={(event) => event.preventDefault()} onPointerLeave={() => setActive(-1)}>
      {parts.map((part, i) => (
        <div class="part" role="group" aria-label={part.title} key={i}>
          {part.title && <div class="caption">{part.title}</div>}
          {part.entries.map((entry) => {
            const place = ++index, isBack = hasBack && place === 0, can = !!(entry.run || entry.children)
            return (
              <button
                key={idOf(entry)} id={`${id}-${place}`} class={`line ${active === place || opened === place ? 'lit' : ''} ${isBack ? 'title' : ''}`} type="button" tabIndex={-1} disabled={!can} role={entry.isOn != null && hasMarks ? 'menuitemradio' : 'menuitem'} aria-checked={entry.isOn} aria-haspopup={entry.children ? 'menu' : undefined}
                onPointerMove={(event) => { if (event.pointerType !== 'mouse' || active === place) return; keyboard = false; setActive(place); hover?.(entry, event.currentTarget.getBoundingClientRect(), place) }}
                onClick={(event) => { keyboard = false; if (isBack) return left(); choose(entry, event.currentTarget.getBoundingClientRect(), place) }}
              >
                {isBack ? <Icon name="back" size={16} /> : hasMarks && <span class="mark">{entry.isOn && <Icon name="check" size={17} />}</span>}
                <span class="words">{entry.title}</span>
                {entry.children && <Icon name="forward" size={14} />}
              </button>
            )
          })}
        </div>
      ))}
    </div>
  )
}
