// Shows an EPUB chapter as a column of text in the app's colours. It's in a frame of its own that can't run or load anything.
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { canHover } from '../state/device'
import { isCompact } from '../ui/metrics'
import { addresses, readChapter, type Chapter } from './clean'
import type { Files } from './files'
import { giveKeyboard } from './frame'

const POLICY = "default-src 'none'; img-src blob: data:; media-src blob: data:; font-src blob: data:; style-src 'unsafe-inline'"
const EMPTY = `<!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${POLICY}"><meta name="viewport" content="width=device-width,initial-scale=1"><style>html{background:#0d0e0f;color-scheme:dark}</style></head><body></body></html>`
/** Justified text leaves rivers of space in a column as narrow as a phone's. */
const look = (isNarrow: boolean) => `html{background:#0d0e0f!important;overflow-x:hidden!important;color-scheme:dark;scrollbar-color:rgba(236,234,230,.3) transparent;scrollbar-width:thin;-webkit-text-size-adjust:100%;text-size-adjust:100%}
body{box-sizing:border-box!important;overflow-x:clip!important;overflow-wrap:break-word;background:#0d0e0f!important;color:#eceae6!important;font:400 20px/1.65 ui-serif,Georgia,serif!important;max-width:38em;margin:0 auto!important;padding:${isNarrow ? '24px 22px 120px' : '40px 32px 140px'}!important}pre{white-space:pre-wrap!important}
body *{color:inherit!important;background:transparent!important}p{font-size:inherit!important;line-height:inherit!important}a{color:#eceae6!important}img,svg,image{max-width:100%!important;height:auto!important}${isNarrow ? '@media(max-width:600px){p{text-align:start!important}}' : ''}`

/** What's at the top of the window: the number of a block in the chapter and how much of it has gone by. Unlike a distance it's still right when the text is laid out anew. */
interface Spot { chapter: number; block: number; part: number }
const written = ({ chapter, block, part }: Spot) => (block < 0 ? String(chapter) : `${chapter}:${block}:${part.toFixed(4)}`)
export function readSpot(text: string | undefined): Spot | null {
  const [chapter, block = -1, part = 0] = (text ?? '').split(':').map(Number)
  return text && [chapter, block, part].every(Number.isFinite) ? { chapter, block, part } : null
}
function spotIn(document: Document, chapter: number): Spot {
  const window = document.defaultView!, top = { chapter, block: -1, part: 0 }
  if (window.scrollY < 2) return top
  for (let y = 1; y < Math.min(400, window.innerHeight); y += 9) {
    let element = document.elementFromPoint(window.innerWidth / 2, y)
    while (element && element !== document.body && /^(inline|contents|ruby)/.test(window.getComputedStyle(element).display)) element = element.parentElement
    if (!element || element === document.body || element === document.documentElement) continue
    const box = element.getBoundingClientRect()
    return { chapter, block: [...document.body.getElementsByTagName('*')].indexOf(element), part: -box.top / Math.max(1, box.height) }
  }
  return top
}
function goTo(document: Document, { block, part }: Spot) {
  const element = document.body.getElementsByTagName('*')[block], window = document.defaultView!
  if (!element) return window.scrollTo(0, 0)
  const box = element.getBoundingClientRect()
  window.scrollTo(0, window.scrollY + box.top + part * box.height)
}
const depthIn = ({ scrollY, innerHeight, document }: Window) => Math.min(1, Math.max(0, scrollY / Math.max(1, document.documentElement.scrollHeight - innerHeight)))

function fill(document: Document, chapter: Chapter, isNarrow: boolean) {
  const root = document.documentElement, body = document.body
  for (const [element, attributes] of [[root, chapter.root], [body, chapter.body]] as const) {
    for (const name of element.getAttributeNames()) element.removeAttribute(name)
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, value)
  }
  for (const old of document.head.querySelectorAll('style')) old.remove()
  document.head.append(...[...chapter.sheets, look(isNarrow)].map((css) => { const style = document.createElement('style'); style.textContent = css; return style }))
  body.replaceChildren(chapter.content)
}

const wait = (ms: number) => new Promise<void>((resolve) => { setTimeout(resolve, ms) })
const loaded = (image: HTMLImageElement) => (image.complete ? null : new Promise((resolve) => { image.onload = image.onerror = resolve }))
/** Older Safaris don't tell the page what happens in a frame that mustn't run scripts. */
function hears(document: Document): boolean {
  let did = false
  document.addEventListener('bloom', () => { did = true }, { once: true })
  document.dispatchEvent(new Event('bloom'))
  return did
}

interface ChapterReaderProps { title: string; files: Files; chapters: string[]; place: number; /** Where the book was left. */ start?: string; onPlace: (place: number) => void; /** Told where in the chapter the reader is, and how much of it is above. */ onSpot: (spot: string, depth: number) => void }
export function ChapterReader({ title, files, chapters, start, ...props }: ChapterReaderProps) {
  const { place } = props, latest = useRef(props), frame = useRef<HTMLIFrameElement>(null), narrow = isCompact.value || !canHover
  latest.current = props
  // A Safari like that only listens when the frame may run scripts. There are none left in the book by then, and the frame's own policy forbids them as well.
  const [isDeaf, setDeaf] = useState(false), [inside, setInside] = useState<Document | null>(null)
  /** A file of the book that isn't one of its chapters, such as a page of notes. */
  const [aside, setAside] = useState<{ file: string; place: number } | null>(null), name = aside?.place === place ? aside.file : chapters[place]
  const book = useMemo(() => addresses(files), [files]), last = useRef(readSpot(start)), fragment = useRef(''), shown = useRef<{ name: string; links: Chapter['links'] } | null>(null), settled = useRef(0)
  useEffect(() => book.forget, [book])

  /** Goes to where a link points, or to where the reader was. */
  const reach = (document: Document) => {
    const window = document.defaultView!, target = fragment.current && document.getElementById(fragment.current)
    settled.current = target ? 0 : performance.now() + 150
    if (target) window.scrollTo(0, window.scrollY + target.getBoundingClientRect().top - 24)
    else if (last.current?.chapter === latest.current.place && shown.current?.name === chapters[latest.current.place]) goTo(document, last.current)
    else window.scrollTo(0, 0)
    fragment.current = ''
  }
  const follow = (link: Element, document: Document) => {
    const target = shown.current?.links.get(link), { place, onPlace } = latest.current
    if (!target) return
    if ('address' in target) return void window.open(target.address, '_blank', 'noopener,noreferrer')
    fragment.current = target.fragment
    const index = chapters.indexOf(target.file)
    if (target.file === shown.current!.name) { if (target.fragment) reach(document) }
    // A link to another chapter turns to it, so the page count stays right.
    else if (index >= 0) { setAside(null); onPlace(index) }
    else if (files.has(target.file) && /html?$/i.test(target.file)) setAside({ file: target.file, place })
  }

  // The frame is there for as long as the book is open, and its chapters come and go in it.
  useEffect(() => {
    if (!inside) return
    const window = inside.defaultView!, stop = new AbortController(), options = { signal: stop.signal, passive: true }
    let timer = 0, touch: { x: number; y: number; time: number } | null = null
    const save = () => {
      clearTimeout(timer)
      timer = 0
      const { place, onSpot } = latest.current
      if (shown.current?.name !== chapters[place]) return
      last.current = spotIn(inside, place)
      onSpot(written(last.current), depthIn(window))
    }
    const flush = () => { if (timer) save() }
    inside.addEventListener('scroll', () => { if (performance.now() > settled.current) timer ||= globalThis.window.setTimeout(save, 200) }, options)
    inside.addEventListener('click', (event) => { const link = (event.target as Element).closest?.('a'); if (link) { event.preventDefault(); follow(link, inside) } }, { signal: stop.signal })
    // The app's own keys still count while the book has the keyboard.
    inside.addEventListener('keydown', (event) => {
      const { key, code, shiftKey, ctrlKey, metaKey, altKey, repeat } = event
      if (!dispatchEvent(new KeyboardEvent('keydown', { key, code, shiftKey, ctrlKey, metaKey, altKey, repeat, cancelable: true }))) event.preventDefault()
    }, { signal: stop.signal })
    inside.addEventListener('touchstart', ({ touches }) => { touch = touches.length === 1 ? { x: touches[0].clientX, y: touches[0].clientY, time: performance.now() } : null }, options)
    inside.addEventListener('touchend', ({ changedTouches: [end] }) => {
      if (!touch || performance.now() - touch.time > 600 || inside.getSelection()?.isCollapsed === false) return
      const x = end.clientX - touch.x, y = end.clientY - touch.y, next = latest.current.place + (x < 0 ? 1 : -1)
      if (Math.abs(x) > 50 && Math.abs(x) > Math.abs(y) * 1.5 && next in chapters) latest.current.onPlace(next)
    }, options)
    addEventListener('pagehide', flush, options)
    // The same words stay at the top when the window changes its size.
    const watcher = new ResizeObserver(() => { if (shown.current && last.current?.chapter === latest.current.place) { settled.current = performance.now() + 150; goTo(inside, last.current) } })
    watcher.observe(frame.current!)
    return () => { flush(); stop.abort(); watcher.disconnect() }
  }, [inside])

  useEffect(() => {
    if (!inside) return
    let isOver = false
    const show = async () => {
      const chapter = await readChapter(inside, name, files, book.link), waiting = [...chapter.content.querySelectorAll('img')].map(loaded)
      await Promise.race([Promise.all(waiting), wait(3000)])
      if (isOver) return
      const element = frame.current!
      element.classList.remove('appears')
      element.style.opacity = '0'
      shown.current = { name, links: chapter.links }
      fill(inside, chapter, narrow)
      await Promise.race([inside.fonts.ready, wait(800)])
      if (isOver) return
      reach(inside)
      element.style.opacity = ''
      element.classList.add('appears')
      giveKeyboard(inside.defaultView!)
    }
    show().catch(() => {})
    return () => { isOver = true }
  }, [inside, name, narrow])

  const arrive = () => {
    const document = frame.current?.contentDocument
    if (!document?.body) return
    if (!isDeaf && !hears(document)) setDeaf(true); else setInside(document)
  }
  return <iframe key={String(isDeaf)} ref={frame} class="chapter" title={title} sandbox={isDeaf ? 'allow-same-origin allow-scripts' : 'allow-same-origin'} srcdoc={EMPTY} onLoad={arrive} />
}
