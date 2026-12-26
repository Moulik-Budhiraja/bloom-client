// The parts of a browser that the code asks for, without a browser. Import this before anything from src.
export const kept = new Map<string, string>()
/** What only this tab keeps. */
export const own = new Map<string, string>()
const storageOf = (kept: Map<string, string>) => ({ getItem: (name: string) => kept.get(name) ?? null, setItem: (name: string, value: string) => void kept.set(name, String(value)), removeItem: (name: string) => void kept.delete(name) })
const listeners = new Map<string, Set<(event: any) => void>>()
const listen = (name: string, run: (event: any) => void) => { listeners.set(name, (listeners.get(name) ?? new Set()).add(run)) }
export const tell = (name: string, event: any = {}) => { for (const run of [...listeners.get(name) ?? []]) run(event) }

/** Entries as a browser keeps them. Going back takes a moment, like it does there. */
export const entries: { state: any; hash: string }[] = [{ state: null, hash: '' }]
export let current = 0
const place = { get hash() { return entries[current].hash }, host: 'films.example', hostname: 'films.example', origin: 'https://films.example', protocol: 'https:', pathname: '/', search: '', href: 'https://films.example/' }
const past = {
  scrollRestoration: 'auto',
  get state() { return entries[current].state },
  get length() { return entries.length },
  pushState(state: any, _: string, hash: string) { entries.splice(current + 1, Infinity, { state: structuredClone(state), hash }); current++ },
  replaceState(state: any, _: string, hash: string) { entries[current] = { state: structuredClone(state), hash } },
  go(by: number) { setTimeout(() => { const next = current + by; if (next < 0 || next >= entries.length) return; current = next; tell('popstate') }) },
  back() { past.go(-1) },
  forward() { past.go(1) },
}
/** A link that was followed or an address that was typed. */
export const follow = (hash: string) => { entries.splice(current + 1, Infinity, { state: null, hash }); current++; tell('popstate') }

const give = (name: string, value: unknown) => Object.defineProperty(globalThis, name, { value, configurable: true, writable: true })
give('localStorage', storageOf(kept))
give('sessionStorage', storageOf(own))
give('location', place)
give('history', past)
give('addEventListener', listen)
give('removeEventListener', (name: string, run: (event: any) => void) => listeners.get(name)?.delete(run))
give('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
give('getComputedStyle', () => ({ getPropertyValue: () => '' }))
give('innerWidth', 1440)
give('innerHeight', 900)
const element = () => ({ style: {}, dataset: {}, classList: { add() {}, remove() {}, toggle() {} }, setAttribute() {}, append() {}, addEventListener() {}, canPlayType: () => '' })
/** A video that does what it's told at once, and says so. */
export class Media {
  style = {}; src = ''; currentSrc = ''; paused = true; ended = false; seeking = false; currentTime = 0; duration = NaN; readyState = 0; volume = 1; muted = false; playbackRate = 1; defaultPlaybackRate = 1; error: any = null; videoWidth = 1920; videoHeight = 1080
  buffered = { length: 0, start: () => 0, end: () => 0 }; seekable = { length: 0, start: () => 0, end: () => 0 }
  /** Refuses to begin outside a touch, as Safari does. */
  isRefusing = false
  private listeners = new Map<string, (() => void)[]>()
  addEventListener(name: string, run: () => void) { this.listeners.set(name, [...this.listeners.get(name) ?? [], run]) }
  removeEventListener() {}
  tell(name: string) { for (const run of this.listeners.get(name) ?? []) run() }
  setAttribute() {}
  querySelectorAll() { return [] }
  removeAttribute(name: string) { if (name === 'src') { this.src = ''; this.currentSrc = ''; this.readyState = 0; this.currentTime = 0; this.duration = NaN } }
  load() { this.currentSrc = this.src }
  async play() { if (this.isRefusing) throw new DOMException('', 'NotAllowedError'); if (!this.paused) return; this.paused = false; this.tell('play') }
  pause() { if (this.paused) return; this.paused = true; this.tell('pause') }
  canPlayType(type: string) { return /mpegurl|mp4/.test(type) ? 'probably' : '' }
  /** The first picture is there, and it goes on from that place. */
  arrives(duration = 600) { this.duration = duration; this.readyState = 4; this.currentTime = Number(/#t=([\d.]+)/.exec(this.src)?.[1] ?? 0); this.tell('loadedmetadata'); this.tell('loadeddata'); if (!this.paused) this.tell('playing') }
}
give('document', { createElement: (name: string) => (name === 'video' || name === 'audio' ? new Media() : element()), documentElement: element(), body: element(), head: element(), addEventListener() {}, removeEventListener() {}, querySelector: () => null, querySelectorAll: () => [], visibilityState: 'visible', hidden: false })
give('window', globalThis)

export interface Asked { method: string; path: string; query: URLSearchParams; headers: Record<string, string>; body: any }
/** Answers what the app asks a server for, and keeps what it asked. */
export function serve(answer: (asked: Asked) => unknown): Asked[] {
  const all: Asked[] = []
  give('fetch', async (url: string, { method = 'GET', headers = {}, body }: any = {}) => {
    const [path, query] = url.split('?'), asked = { method, path, query: new URLSearchParams(query), headers, body: body ? JSON.parse(body) : undefined }
    all.push(asked)
    const found = await answer(asked)
    if (found instanceof Response) return found
    return found === undefined ? new Response(null, { status: 404 }) : new Response(JSON.stringify(found), { headers: { 'Content-Type': 'application/json' } })
  })
  return all
}
export const wait = (time = 5) => new Promise((resolve) => setTimeout(resolve, time))
/** Waits as long as it takes on a busy machine, up to five seconds and more. */
export async function until(isSo: () => unknown) { for (let i = 0; i < 500 && !isSo(); i++) await wait(10); if (!isSo()) throw new Error(`It never came to ${isSo}`) }
