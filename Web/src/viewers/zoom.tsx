// Pinch, scroll or double-click to zoom, and drag to look around. At its own size a drag sideways turns to the next one, on a touch screen.
import type { ComponentChildren } from 'preact'
import { useLayoutEffect, useRef } from 'preact/hooks'

interface Point { x: number; y: number }
interface ZoomableProps { /** Another page starts at its own size again. */ page: string; doubleTap?: boolean; onZoom?: (zoomed: boolean) => void; onTurn: (by: 1 | -1) => void; onTap?: (at: Point, isTouch: boolean) => void; onDismiss?: () => void; children: ComponentChildren }

const MOST = 8
export function Zoomable({ page, ...props }: ZoomableProps) {
  const surface = useRef<HTMLDivElement>(null), inside = useRef<HTMLDivElement>(null), latest = useRef(props)
  latest.current = props
  const reset = useRef(() => {})
  useLayoutEffect(() => {
    const element = surface.current!, content = inside.current!, stop = new AbortController(), options = { signal: stop.signal, passive: false }
    let zoom = 1, offset: Point = { x: 0, y: 0 }
    const fingers = new Map<number, Point>()
    let start = { at: { x: 0, y: 0 }, offset, zoom, apart: 0 }, hasMoved = false, wasPinched = false, tapped = { x: 0, y: 0, time: 0 }, waiting = 0

    const place = (motion = '') => {
      content.style.transition = motion && `transform ${motion} ease-out`
      content.style.transform = zoom === 1 ? '' : `translate(${offset.x}px, ${offset.y}px) scale(${zoom})`
      if (element.classList.contains('zoomed') !== (zoom > 1)) latest.current.onZoom?.(zoom > 1)
      element.classList.toggle('zoomed', zoom > 1)
    }
    /** Keeps the picture from being dragged off the screen. */
    const held = ({ x, y }: Point): Point => {
      const [across, down] = [element.clientWidth * (zoom - 1) / 2, element.clientHeight * (zoom - 1) / 2]
      return { x: Math.min(across, Math.max(-across, x)), y: Math.min(down, Math.max(-down, y)) }
    }
    const fromMiddle = (event: { clientX: number; clientY: number }): Point => {
      const box = element.getBoundingClientRect()
      return { x: event.clientX - box.left - box.width / 2, y: event.clientY - box.top - box.height / 2 }
    }
    /** What was at one point before is at another once it's bigger. */
    const zoomTo = (next: number, from: Point, to = from, old = { zoom, offset }) => {
      zoom = Math.min(MOST, Math.max(1, next))
      const ratio = zoom / old.zoom
      offset = held({ x: to.x - (from.x - old.offset.x) * ratio, y: to.y - (from.y - old.offset.y) * ratio })
    }
    reset.current = () => { zoom = 1; offset = { x: 0, y: 0 }; place() }

    const begin = () => {
      const [one, two] = [...fingers.values()]
      start = { at: two ? { x: (one.x + two.x) / 2, y: (one.y + two.y) / 2 } : one, offset, zoom, apart: two ? Math.hypot(one.x - two.x, one.y - two.y) : 0 }
    }
    element.addEventListener('pointerdown', (event) => {
      if (event.button !== 0) return
      if (!fingers.size) { hasMoved = false; wasPinched = false }
      fingers.set(event.pointerId, fromMiddle(event))
      if (fingers.size > 1) wasPinched = true
      element.setPointerCapture(event.pointerId)
      begin()
    }, options)
    element.addEventListener('pointermove', (event) => {
      if (!fingers.has(event.pointerId)) return
      // The button was let go where the browser couldn't tell.
      if (!event.buttons) { fingers.delete(event.pointerId); return }
      fingers.set(event.pointerId, fromMiddle(event))
      const [one, two] = [...fingers.values()], now = two ? { x: (one.x + two.x) / 2, y: (one.y + two.y) / 2 } : one
      if (Math.hypot(now.x - start.at.x, now.y - start.at.y) > (event.pointerType === 'mouse' ? 3 : 8)) hasMoved = true
      if (two) zoomTo(start.zoom * Math.hypot(one.x - two.x, one.y - two.y) / Math.max(1, start.apart), start.at, now, start)
      else if (zoom > 1 && hasMoved) offset = held({ x: start.offset.x + now.x - start.at.x, y: start.offset.y + now.y - start.at.y })
      else return
      place()
    }, options)
    const lift = (event: PointerEvent) => {
      const at = fingers.get(event.pointerId)
      if (!at) return
      fingers.delete(event.pointerId)
      if (fingers.size) return begin()
      if (event.type === 'pointercancel' || wasPinched) return
      if (!hasMoved) return tap(at, event.pointerType !== 'mouse')
      if (zoom > 1 || event.pointerType === 'mouse') return
      const x = at.x - start.at.x, y = at.y - start.at.y
      if (Math.abs(x) > Math.abs(y)) { if (Math.abs(x) > 50) latest.current.onTurn(x < 0 ? 1 : -1) } else if (y > 90) latest.current.onDismiss?.()
    }
    element.addEventListener('pointerup', lift, options)
    element.addEventListener('pointercancel', lift, options)

    const tap = (at: Point, isTouch: boolean) => {
      const { doubleTap = true, onTap } = latest.current, now = performance.now()
      if (!doubleTap) return onTap?.(at, isTouch)
      clearTimeout(waiting)
      if (now - tapped.time < 320 && Math.hypot(at.x - tapped.x, at.y - tapped.y) < 40) {
        tapped.time = 0
        if (zoom > 1) { zoom = 1; offset = { x: 0, y: 0 } } else zoomTo(2.5, at)
        return place('.25s')
      }
      tapped = { ...at, time: now }
      waiting = window.setTimeout(() => latest.current.onTap?.(at, isTouch), 260)
    }

    element.addEventListener('wheel', (event) => {
      event.preventDefault()
      // A pinch on a trackpad comes as a scroll with the control key down.
      const by = event.deltaY * (event.deltaMode === 1 ? 18 : event.deltaMode === 2 ? 400 : 1)
      zoomTo(zoom * Math.exp(-by * (event.ctrlKey ? 0.01 : 0.002)), fromMiddle(event))
      place(Math.abs(by) > 40 ? '.12s' : '')
    }, options)
    // Safari has events of its own for a pinch on a trackpad.
    let grown = 1
    element.addEventListener('gesturestart', (event) => { event.preventDefault(); grown = zoom }, options)
    element.addEventListener('gesturechange', (event) => { event.preventDefault(); if (!fingers.size) { const pinch = event as Event & { scale: number; clientX: number; clientY: number }; zoomTo(grown * pinch.scale, fromMiddle(pinch)); place() } }, options)
    const watcher = new ResizeObserver(() => { if (zoom > 1) { offset = held(offset); place() } })
    watcher.observe(element)
    return () => { stop.abort(); watcher.disconnect(); clearTimeout(waiting) }
  }, [])
  useLayoutEffect(() => reset.current(), [page])
  return <div class="zoomable" ref={surface}><div class="fill" ref={inside}>{props.children}</div></div>
}
