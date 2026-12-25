import { signal } from '@preact/signals'
import { createContext, type ComponentChildren } from 'preact'
import { useContext, useEffect, useLayoutEffect, useRef } from 'preact/hooks'
import { useIsActive } from '../state/pages'
import { topRequests } from '../state/router'

/** How far the page in front has scrolled under the bar, from 0 to 1. */
export const glass = signal(0)
export const ScrollContext = createContext<{ current: HTMLDivElement | null }>({ current: null })
export const useScroller = () => useContext(ScrollContext)
/** Where a page was left, for when Back makes it again. */
const places = new Map<string, number>()
export const PlaceContext = createContext('')

/** A page that scrolls under the bar. */
export function PageScroll({ children, class: extra = '', hasTop = true, onMove }: { children: ComponentChildren; class?: string; hasTop?: boolean; /** Told how far the page has scrolled, before anything is drawn. */ onMove?: (top: number) => void }) {
  const scroller = useRef<HTMLDivElement>(null), isActive = useIsActive(), place = useContext(PlaceContext), asked = useRef(topRequests.peek())
  const look = () => { const element = scroller.current; if (element) onMove?.(element.scrollTop); if (element && isActive) glass.value = Math.round(Math.min(1, Math.max(0, element.scrollTop / 60)) * 20) / 20 }
  useLayoutEffect(() => { look() }, [isActive])
  useLayoutEffect(() => {
    // What the page holds may take a moment to be there.
    const wanted = places.get(place) ?? 0, element = scroller.current!
    if (!wanted) return
    const reach = () => { if (element.scrollTop < wanted - 1) element.scrollTop = wanted; if (element.scrollTop >= wanted - 1) watcher.disconnect() }
    const watcher = new ResizeObserver(reach), stop = () => watcher.disconnect()
    for (const child of element.children) watcher.observe(child)
    reach()
    element.addEventListener('wheel', stop, { once: true, passive: true })
    element.addEventListener('touchstart', stop, { once: true, passive: true })
    const timer = setTimeout(stop, 3000)
    return () => { stop(); clearTimeout(timer) }
  }, [])
  const request = topRequests.value
  useEffect(() => { if (request !== asked.current && isActive) scroller.current?.scrollTo({ top: 0, behavior: 'smooth' }); asked.current = request }, [request, isActive])
  return (
    <ScrollContext.Provider value={scroller}>
      <div class={`scroll ${extra}`} ref={scroller} tabIndex={-1} onScroll={() => { look(); if (scroller.current) { places.delete(place); places.set(place, scroller.current.scrollTop); if (places.size > 60) places.delete(places.keys().next().value!) } }}>
        <div class={`page-body ${hasTop ? '' : 'bare'}`}>{children}</div>
      </div>
    </ScrollContext.Provider>
  )
}
