import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { GlobalWorkerOptions, TextLayer, getDocument, version, type PDFDocumentProxy, type PDFPageProxy } from 'pdfjs-dist/legacy/build/pdf.mjs'
import { canHover } from '../state/device'
import { Unreadable } from './files'
import { giveKeyboard } from './frame'

const FOLDER = `/bloom/pdf-${version}/`
export interface PdfBook { document: PDFDocumentProxy; pages: PDFPageProxy[]; close: () => void }
export async function openPdf(data: Uint8Array): Promise<PdfBook> {
  GlobalWorkerOptions.workerSrc = FOLDER + 'worker.js'
  const task = getDocument({ data, cMapUrl: FOLDER + 'cmaps/', iccUrl: FOLDER + 'iccs/', standardFontDataUrl: FOLDER + 'standard_fonts/', wasmUrl: FOLDER + 'wasm/', verbosity: 0 })
  const close = () => { task.destroy().catch(() => {}) }
  try {
    const document = await task.promise
    // Every page may have a size of its own, and all of them are needed to know how long the book is.
    return { document, pages: await Promise.all(Array.from({ length: document.numPages }, (_, i) => document.getPage(i + 1))), close }
  } catch { close(); throw new Unreadable() }
}

/** The most pixels for a picture of a page. No browser gives a canvas much more than the first, and a phone runs out of memory when a few of its pages are that big. */
const MOST = canHover ? 16e6 : 4e6
const sizeOf = (page: PDFPageProxy) => page.getViewport({ scale: 1 })

/** Draws a page, or a part of it, and gives back how to stop. */
function draw(page: PDFPageProxy, density: number, part: { x: number; y: number; width: number; height: number }, done: (canvas: HTMLCanvasElement) => void): () => void {
  const canvas = document.createElement('canvas')
  canvas.width = Math.max(1, Math.round(part.width * density))
  canvas.height = Math.max(1, Math.round(part.height * density))
  const task = page.render({ canvas, viewport: page.getViewport({ scale: density }), transform: [1, 0, 0, 1, -part.x * density, -part.y * density] })
  task.promise.then(() => done(canvas), () => {})
  return () => task.cancel()
}
/** Safari holds on to the memory of a canvas until it's made small. */
const forget = (canvas: HTMLCanvasElement | null) => { if (canvas) { canvas.width = canvas.height = 0; canvas.remove() } }

interface SheetProps { page: PDFPageProxy; index: number; isNear: boolean; /** How big it's shown, once that has settled. */ scale: number; /** Changes whenever the reader has come to rest. */ rest: number; onLink: (target: unknown) => void }
function Sheet({ page, index, isNear, scale, rest, onLink }: SheetProps) {
  const holder = useRef<HTMLDivElement>(null), whole = useRef<HTMLCanvasElement | null>(null), close = useRef<HTMLCanvasElement | null>(null), { width, height } = sizeOf(page)
  const wanted = scale * Math.min(3, devicePixelRatio || 1), density = Math.min(wanted, Math.sqrt(MOST / (width * height)))
  useEffect(() => {
    if (!isNear || !scale) return
    return draw(page, density, { x: 0, y: 0, width, height }, (canvas) => { forget(whole.current); whole.current = canvas; holder.current?.prepend(canvas) })
  }, [page, isNear, density])
  // From far in, the whole page would be too big to draw, so what can be seen of it is drawn over it.
  useEffect(() => {
    if (!isNear || wanted < density * 1.1) { forget(close.current); close.current = null; return }
    const box = holder.current!.getBoundingClientRect(), view = holder.current!.closest('.pdf')!.getBoundingClientRect(), actual = box.width / width
    const x = Math.max(0, (view.left - box.left) / actual), y = Math.max(0, (view.top - box.top) / actual), right = Math.min(width, (view.right - box.left) / actual), bottom = Math.min(height, (view.bottom - box.top) / actual)
    if (right <= x || bottom <= y) return
    return draw(page, wanted, { x, y, width: right - x, height: bottom - y }, (canvas) => {
      forget(close.current)
      close.current = canvas
      Object.assign(canvas.style, { left: `${x / width * 100}%`, top: `${y / height * 100}%`, width: `${(right - x) / width * 100}%`, height: `${(bottom - y) / height * 100}%` })
      whole.current?.after(canvas)
    })
  }, [page, isNear, wanted, density, rest])
  useEffect(() => { if (!isNear) return; return () => { forget(whole.current); forget(close.current); whole.current = close.current = null; page.cleanup() } }, [isNear])

  // The words lie over the picture unseen, so that they can be chosen, copied and read out.
  const words = useRef<HTMLDivElement>(null), [links, setLinks] = useState<any[]>([])
  useEffect(() => {
    if (!isNear) return
    const layer = new TextLayer({ textContentSource: page.streamTextContent(), container: words.current!, viewport: sizeOf(page) })
    let isOver = false
    layer.render().catch(() => {})
    page.getAnnotations().then((all) => { if (!isOver) setLinks(all.filter((one) => one.subtype === 'Link' && (one.url || one.dest))) }, () => {})
    return () => { isOver = true; layer.cancel(); words.current?.replaceChildren(); setLinks([]) }
  }, [page, isNear])
  return (
    <div class="sheet" ref={holder} data-index={index} style={{ width: `calc(var(--scale) * ${width}px)`, height: `calc(var(--scale) * ${height}px)` }}>
      <div class="textLayer" ref={words} />
      {links.map((link) => {
        const [x1, y1] = sizeOf(page).convertToViewportPoint(link.rect[0], link.rect[1]), [x2, y2] = sizeOf(page).convertToViewportPoint(link.rect[2], link.rect[3])
        const style = { left: `${Math.min(x1, x2) / width * 100}%`, top: `${Math.min(y1, y2) / height * 100}%`, width: `${Math.abs(x2 - x1) / width * 100}%`, height: `${Math.abs(y2 - y1) / height * 100}%` }
        return link.url ? <a key={link.id} href={link.url} target="_blank" rel="noopener noreferrer" aria-label={link.url} style={style} /> : <a key={link.id} href="#" tabIndex={-1} aria-hidden style={style} onClick={(event) => { event.preventDefault(); onLink(link.dest) }} />
      })}
    </div>
  )
}

/** All the pages under each other. The one in the middle of the window is the one that's being read. */
export function PdfPages({ book: { document: file, pages }, place, onPlace }: { book: PdfBook; place: number; onPlace: (place: number) => void }) {
  const scroller = useRef<HTMLDivElement>(null), sheets = useRef<HTMLDivElement>(null), latest = useRef({ place, onPlace })
  latest.current = { place, onPlace }
  const [near, setNear] = useState<ReadonlySet<number>>(new Set()), [settled, setSettled] = useState({ scale: 0, rest: 0 })
  const look = useRef({ fit: 0, zoom: 1, told: place, aimed: -1, resting: 0 }).current

  const sheet = (index: number) => sheets.current!.children[index] as HTMLElement
  const rest = useCallback(() => { clearTimeout(look.resting); look.resting = window.setTimeout(() => setSettled((now) => ({ scale: look.fit * look.zoom, rest: now.rest + 1 })), 160) }, [])
  /** The page at a height in the window. */
  const pageAt = (y: number) => {
    let low = 0, high = pages.length - 1
    while (low < high) { const middle = (low + high + 1) >> 1; if (sheet(middle).offsetTop <= y) low = middle; else high = middle - 1 }
    return low
  }
  /** Changes how big the pages are, and leaves what's at one point of the window where it is. */
  const resize = (change: () => void, x: number, y: number) => {
    const element = scroller.current!, index = pageAt(element.scrollTop + y), one = sheet(index)
    const across = (element.scrollLeft + x - one.offsetLeft) / Math.max(1, one.offsetWidth), down = (element.scrollTop + y - one.offsetTop) / Math.max(1, one.offsetHeight)
    change()
    sheets.current!.style.setProperty('--scale', String(look.fit * look.zoom))
    element.scrollLeft = one.offsetLeft + across * one.offsetWidth - x
    element.scrollTop = one.offsetTop + down * one.offsetHeight - y
    look.aimed = element.scrollTop
    rest()
  }
  const goTo = (index: number) => {
    const element = scroller.current!, one = sheet(index)
    look.told = index
    element.scrollTop = one.offsetTop - 5
    look.aimed = element.scrollTop
    rest()
  }

  useLayoutEffect(() => {
    const element = scroller.current!, stop = new AbortController(), options = { signal: stop.signal, passive: false }
    /** Fits the page to the window without letting a wide window blow it up, until the reader zooms for themselves. */
    const fit = () => { const width = sizeOf(pages[latest.current.place]).width; look.fit = (canHover ? Math.min(element.clientWidth - 40, Math.max(860, element.clientHeight * 1.05)) : element.clientWidth) / Math.max(1, width) }
    fit()
    sheets.current!.style.setProperty('--scale', String(look.fit))
    setSettled({ scale: look.fit, rest: 0 })
    goTo(latest.current.place)
    let width = element.clientWidth
    const watcher = new ResizeObserver(() => { if (element.clientWidth === width || !element.clientWidth) return; width = element.clientWidth; resize(fit, width / 2, 0) })
    watcher.observe(element)

    const zoomTo = (zoom: number, x: number, y: number) => { const box = element.getBoundingClientRect(); resize(() => { look.zoom = Math.min(5, Math.max(canHover ? 0.5 : 1, zoom)) }, x - box.left, y - box.top) }
    element.addEventListener('wheel', (event) => { if (!event.ctrlKey) return; event.preventDefault(); zoomTo(look.zoom * Math.exp(-event.deltaY * (event.deltaMode ? 0.18 : 0.01)), event.clientX, event.clientY) }, options)
    let start = { apart: 0, zoom: 1 }
    const between = ({ touches: [one, two] }: TouchEvent) => ({ apart: Math.hypot(one.clientX - two.clientX, one.clientY - two.clientY), x: (one.clientX + two.clientX) / 2, y: (one.clientY + two.clientY) / 2 })
    element.addEventListener('touchstart', (event) => { if (event.touches.length === 2) { event.preventDefault(); start = { apart: between(event).apart, zoom: look.zoom } } }, options)
    element.addEventListener('touchmove', (event) => { if (event.touches.length !== 2) return; event.preventDefault(); const { apart, x, y } = between(event); zoomTo(start.zoom * apart / Math.max(1, start.apart), x, y) }, options)
    // Safari has events of its own for a pinch on a trackpad.
    element.addEventListener('gesturestart', (event) => { event.preventDefault(); start.zoom = look.zoom }, options)
    element.addEventListener('gesturechange', (event) => { event.preventDefault(); if (canHover) { const pinch = event as Event & { scale: number; clientX: number; clientY: number }; zoomTo(start.zoom * pinch.scale, pinch.clientX, pinch.clientY) } }, options)

    const watched = new IntersectionObserver((changes) => setNear((now) => {
      const next = new Set(now)
      for (const { target, isIntersecting } of changes) { const index = Number((target as HTMLElement).dataset.index); if (isIntersecting) next.add(index); else next.delete(index) }
      return next
    }), { root: element, rootMargin: '80% 0px' })
    for (const one of sheets.current!.children) watched.observe(one)
    giveKeyboard(element)
    return () => { stop.abort(); watcher.disconnect(); watched.disconnect(); clearTimeout(look.resting) }
  }, [])
  useEffect(() => { if (place !== look.told) { goTo(place); giveKeyboard(scroller.current!) } }, [place])

  const scrolled = () => {
    const element = scroller.current!
    rest()
    if (Math.abs(element.scrollTop - look.aimed) < 2) return
    look.aimed = -1
    const isAtEnd = element.scrollTop + element.clientHeight >= element.scrollHeight - 2, index = isAtEnd ? pages.length - 1 : pageAt(element.scrollTop + element.clientHeight / 2)
    if (index !== look.told) { look.told = index; latest.current.onPlace(index) }
  }
  const follow = async (target: any) => {
    try {
      const [page] = (typeof target === 'string' ? await file.getDestination(target) : target) ?? [], index = typeof page === 'number' ? page : await file.getPageIndex(page)
      if (pages[index]) latest.current.onPlace(index)
    } catch { /* It points nowhere. */ }
  }
  return (
    <div class="pdf scroll" ref={scroller} tabIndex={-1} onScroll={scrolled}>
      <div class="sheets" ref={sheets}>{pages.map((page, index) => <Sheet key={index} page={page} index={index} isNear={near.has(index)} scale={settled.scale} rest={settled.rest} onLink={follow} />)}</div>
    </div>
  )
}
