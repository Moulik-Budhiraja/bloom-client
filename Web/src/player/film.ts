// Plays a film's own file in browsers that can't open it themselves. A program beside the page takes it apart as it arrives, and the browser gets the same pictures and sound in a form it knows.
// Nothing is made anew on the server, so it begins and jumps as fast as the file can be read.
import { Landing } from './landing'
import type { Lane, Said, Wanted } from './film/read'
import type { Told } from './film.worker'

declare const FILM_WORKER: string
type Source = typeof MediaSource
interface Streaming extends MediaSource { /** Whether the browser wants more just now, which only Safari says. */ streaming?: boolean }

const managed = (): Source | undefined => (globalThis as any).ManagedMediaSource
const kind = (): Source | undefined => managed() ?? (globalThis as any).MediaSource
const SOUNDS = ['mp4a.40.2', 'mp4a.40.5', 'ac-3', 'ec-3', 'fLaC', 'Opus'].map((codec) => `audio/mp4; codecs="${codec}"`)
let known: string[] | null = null
/** The kinds of sound that the browser takes in pieces. */
const sounds = () => (known ??= SOUNDS.filter((type) => !!kind()?.isTypeSupported(type)))
/** Which sounds a film can have to be played this way. Empty where the browser can't do any of it. */
export function takes(): string[] {
  if (typeof FILM_WORKER === 'undefined' || typeof Worker === 'undefined' || !kind()) return []
  const has = (codec: string) => sounds().some((type) => type.includes(codec)), isPacked = has('fLaC')
  return [has('mp4a.40.2') && 'aac', isPacked && 'flac', has('Opus') && 'opus', (isPacked || has('ac-3')) && 'ac3', (isPacked || has('ec-3')) && 'eac3', isPacked && 'dts', isPacked && 'truehd'].filter((one) => typeof one === 'string')
}
/** Whether the file says itself how loud each channel is, and the browser gets it as it is. */
export const passes = (codec: string) => sounds().some((type) => type.includes({ ac3: 'ac-3', eac3: 'ec-3', aac: 'mp4a.40.2', opus: 'Opus', flac: 'fLaC' }[codec] ?? '-'))

let spare: Worker | null = null
/** Has a program waiting for the next film. */
export function warm() { if (!spare && takes().length) spare = new Worker(FILM_WORKER, { type: 'module' }) }

/** How many seconds are read ahead while it plays. */
const AHEAD = 40
/** What may be waiting in memory. A film in the best quality has ten megabytes in every second. */
const MOST = 110_000_000
/** How much of a film to have before anyone has chosen it. */
export interface Hold { seconds: number; bytes: number }
type Step = { data: ArrayBuffer; /** Up to where it goes. */ to: number; /** Its pictures that stand by themselves. */ keys?: number[] }
  /** What the pieces after it are, whatever part of the film they're from. */
  | { data: ArrayBuffer; type: string }
  /** Something to throw away. */
  | { from: number; to: number }
interface Belt {
  type: string; buffer: SourceBuffer | null; steps: Step[]
  /** Up to where it has come from the file, and up to where the browser has been given it. */
  to: number; given: number
  /** Where the film was when the browser had no more room. It's tried again once it has moved on. */
  fullAt: number | null
}

function mayReadAhead() {
  const line = (navigator as Navigator & { connection?: { type?: string; saveData?: boolean; effectiveType?: string } }).connection
  return !line?.saveData && line?.type !== 'cellular' && !/2g/.test(line?.effectiveType ?? '') && !document.hidden
}

export class Film {
  duration = 0
  /** The first pictures are here. */
  readonly ready: Promise<void>
  on = { failed: (_reason: string, _isGone: boolean) => {} }

  /** When something last came from the file. */
  heardAt = Date.now()

  private worker: Worker
  private belts = new Map<Lane, Belt>()
  private turn = 0
  private delay: number
  private retime = 0
  /** Where the last request began, and when it was made. */
  private from: number
  private askedAt = 0
  private asked = 0
  private isOver = false
  private hasEnd = false
  /** When the pictures are that the browser has and that stand by themselves. */
  private keys: number[] = []
  landing?: Landing
  private glance = 0
  private requests = 0
  private waiting = new Map<number, (picture: ImageBitmap | null) => void>()
  private weight = 1e6
  /** How much of what's usually read ahead fits into the browser, and when that last changed. */
  private room = 1
  private roomAt = 0
  private fullAt = 0
  private element: HTMLVideoElement | null = null
  private source: Streaming | null = null
  private url: string | null = null
  private stop = new AbortController()
  private settle!: { resolve: () => void; reject: (problem: Error) => void }

  constructor(wanted: Omit<Wanted, 'until'>, private readonly hold: Hold = { seconds: 12, bytes: 30_000_000 }) {
    this.from = wanted.start
    this.delay = wanted.delay ?? 0
    this.ready = new Promise((resolve, reject) => { this.settle = { resolve, reject } })
    this.ready.catch(() => {})
    warm()
    this.worker = spare!
    spare = null
    this.worker.onmessage = ({ data }: MessageEvent<Said>) => this.hear(data)
    this.worker.onerror = (event) => { event.preventDefault(); this.fail(event.message || "The film can't be read", false) }
    this.tell({ open: { ...wanted, until: this.asked = wanted.start + 4 }, takes: sounds() })
  }

  /** Has it start somewhere else, before it's shown. */
  begin(at: number) { if (Math.abs(at - this.from) > 0.5) this.ask(at, false) }
  /** Shows it in a video element. `relay` is where a television gets it from, which can't take pieces from a page. */
  attach(element: HTMLVideoElement, relay?: string) {
    const Kind = kind()!, source: Streaming = this.source = new Kind(), { signal } = this.stop
    this.element = element
    this.heardAt = Date.now()
    source.addEventListener('sourceopen', () => { if (this.isFilled && !source.sourceBuffers.length) this.back(); else this.move() }, { signal })
    for (const name of ['startstreaming', 'endstreaming']) source.addEventListener(name, () => this.reach(), { signal })
    element.addEventListener('seeking', () => this.seek(), { signal })
    for (const name of ['timeupdate', 'waiting', 'stalled']) element.addEventListener(name, () => this.look(), { signal })
    this.url = URL.createObjectURL(source)
    if (managed()) {
      element.disableRemotePlayback = !relay
      const add = (src: string, type: string) => { const one = document.createElement('source'); one.src = src; one.type = type; element.append(one) }
      add(this.url, 'video/mp4')
      if (relay) add(relay, 'application/vnd.apple.mpegurl')
    } else element.src = this.url
    element.load()
    this.reach()
  }

  /** Refill both tracks at the same playhead, keeping the picture clock unchanged. */
  setAudioDelay(seconds: number) {
    if (this.delay === seconds || this.isOver) return
    this.delay = seconds
    // A run of steps should only refill the buffer once.
    clearTimeout(this.retime)
    this.retime = window.setTimeout(() => {
      if (!this.isOver && !this.isAway) this.ask(this.element?.currentTime ?? this.from, true)
    }, 180)
  }

  /** Wait for the pointer to slow down and let the film itself get a head start. */
  expect(time: number | null) {
    clearTimeout(this.glance)
    if (time == null || !this.element || this.isOver || this.isAway) return
    this.glance = window.setTimeout(() => {
      if (this.isOver || this.isAway || this.range(time) || this.ahead() < 2 || !mayReadAhead()) return
      this.tell({ expect: time })
    }, 100)
  }

  get canTakePictures() { return typeof VideoDecoder !== 'undefined' && typeof OffscreenCanvas !== 'undefined' && mayReadAhead() }

  picture(time: number): Promise<ImageBitmap | null> {
    if (this.isOver || this.isAway || !mayReadAhead() || this.ahead() < 1) return Promise.resolve(null)
    const request = ++this.requests
    return new Promise((resolve) => {
      this.waiting.set(request, resolve)
      this.tell({ expect: time, request })
    })
  }

  close() {
    clearTimeout(this.retime)
    clearTimeout(this.glance)
    for (const resolve of this.waiting.values()) resolve(null)
    this.waiting.clear()
    if (this.isOver) return
    this.isOver = true
    this.stop.abort()
    this.worker.terminate()
    this.settle.reject(new Error('Closed'))
    if (this.url) URL.revokeObjectURL(this.url)
    if (this.element) for (const one of [...this.element.querySelectorAll('source')]) one.remove()
    this.belts.clear()
  }

  private get isFilled() { return [...this.belts.values()].some((one) => one.buffer) }
  /** A television gets it from the server just now, and the browser has thrown away what it was given. */
  private get isAway() { return this.source?.readyState === 'closed' && this.isFilled }

  private tell(told: Told) { this.worker.postMessage(told) }
  private fail(reason: string, isGone: boolean) {
    if (this.isOver) return
    this.close()
    this.on.failed(reason, isGone)
  }

  private hear(said: Said) {
    if (said.what === 'still') {
      const resolve = this.waiting.get(said.request)
      if (resolve) resolve(said.picture)
      else said.picture?.close()
      this.waiting.delete(said.request)
      return
    }
    if (this.isOver) return
    this.heardAt = Date.now()
    if (said.what === 'failed') return this.fail(said.reason, said.isGone)
    if (said.what === 'known') {
      const refused = Object.values(said.types).find((type) => !kind()!.isTypeSupported(type))
      if (refused) return this.fail(`The browser doesn't take ${refused}`, false)
      this.duration = said.duration
      this.landing = new Landing(said.keys)
      this.weight = Math.max(50_000, said.weight)
      for (const [lane, type] of Object.entries(said.types)) this.belts.set(lane as Lane, { type, buffer: null, steps: [], to: this.from, given: this.from, fullAt: null })
      this.reach()
      return this.move()
    }
    if (said.what === 'end') { if (said.turn === this.turn) { this.hasEnd = true; this.settle.resolve(); this.move() } return }
    // What was asked for before a jump may still arrive after it.
    const belt = this.belts.get(said.lane)
    if (!belt || (said.what === 'piece' && said.turn !== this.turn)) return
    if (said.what === 'kind') belt.steps.push({ data: said.data, type: said.type })
    else { belt.steps.push({ data: said.data, to: said.to, keys: said.keys }); belt.to = Math.max(belt.to, said.to) }
    if ([...this.belts.values()].every((one) => one.steps.length > 1 || one.buffer)) this.settle.resolve()
    this.move()
  }

  // MARK: Into the browser

  private move() {
    const { source, element } = this
    if (this.isOver || !source || !element || !this.belts.size || source.readyState === 'closed') return
    if (![...this.belts.values()][0].buffer) {
      try {
        source.duration = this.duration
        for (const belt of this.belts.values()) {
          const buffer = belt.buffer = source.addSourceBuffer(belt.type)
          buffer.addEventListener('updateend', () => this.move(), { signal: this.stop.signal })
          buffer.addEventListener('error', () => this.fail("The browser can't play this file", false), { signal: this.stop.signal })
        }
      } catch (problem) { return this.fail((problem as Error).message, false) }
    }
    for (const belt of this.belts.values()) this.next(belt)
    if (this.isOver) return
    if (this.hasEnd && source.readyState === 'open' && [...this.belts.values()].every((one) => !one.steps.length && !one.buffer!.updating)) try { source.endOfStream() } catch { /* It still has something to do. */ }
    this.look()
  }
  private next(belt: Belt) {
    const buffer = belt.buffer!, step = belt.steps[0], { currentTime } = this.element!
    if (!step || buffer.updating || ('data' in step && belt.fullAt != null && Math.abs(currentTime - belt.fullAt) < 1)) return
    belt.fullAt = null
    try {
      if ('type' in step && step.type !== belt.type) { buffer.changeType(step.type); belt.type = step.type }
      if ('data' in step) buffer.appendBuffer(step.data); else if (buffer.buffered.length) buffer.remove(step.from, step.to)
      if (!('data' in step)) this.keys = this.keys.filter((one) => one >= step.to)
      else if ('to' in step) { belt.given = Math.max(belt.given, step.to); if (step.keys) this.keys.push(...step.keys) }
      belt.steps.shift()
      if (!buffer.updating) this.next(belt)
    } catch (problem) {
      if ((problem as Error).name !== 'QuotaExceededError') return this.fail((problem as Error).message, false)
      // It's full. What was seen goes first, and less is read ahead for a while. What's already here comes to the same end, so that counts once.
      if (Date.now() - this.fullAt > 10_000) { this.room = Math.max(0.25, this.room * 0.8); this.fullAt = this.roomAt = Date.now() }
      const { buffered } = buffer, to = this.past(currentTime - 5)
      if (buffered.length && buffered.start(0) < to - 1) { belt.steps.unshift({ from: 0, to }); this.next(belt) } else belt.fullAt = currentTime
    }
  }
  /** Up to where what was seen can go. The browser goes on from there to the next picture that stands by itself, so that has to be one that was seen as well. */
  private past(to: number) { const { currentTime } = this.element!; return Math.min(to, Math.max(...this.keys.filter((one) => one <= currentTime)) - 0.001) }

  /** How far to read from here. */
  private reach() {
    if (this.isOver || this.isAway) return
    // One busy scene doesn't say much about the rest of the film.
    if (this.room < 1 && Date.now() - this.roomAt > 20_000) { this.room = Math.min(1, this.room * 1.1); this.roomAt = Date.now() }
    const { element, source } = this, at = element && element.readyState ? Math.max(element.currentTime, this.from) : this.from, seconds = element ? Math.min(AHEAD, Math.max(6, MOST / this.weight)) * this.room : Math.min(this.hold.seconds, Math.max(3, this.hold.bytes / this.weight))
    const isFull = element && source?.streaming === false && this.ahead() > 10, until = isFull ? this.asked : at + seconds
    if (until > this.asked + 1 || until < this.asked - 5) this.tell({ reach: this.asked = until })
  }
  /** What's there to play from here on. */
  private ahead() { const range = this.range(this.element!.currentTime); return range ? range[1] - this.element!.currentTime : 0 }
  private range(time: number): [number, number] | null {
    const { buffered } = this.element!
    for (let i = 0; i < buffered.length; i++) if (buffered.start(i) <= time + 0.01 && buffered.end(i) > time) return [buffered.start(i), buffered.end(i)]
    return null
  }

  private seek() {
    if (this.isAway) return
    const time = this.element!.currentTime, belts = [...this.belts.values()]
    if (!belts.length || this.source!.readyState === 'closed') return this.reach()
    // It's here, or begins a moment later, or it's about to come. The browser may have thrown away what it was already given.
    if (this.range(time) || this.range(time + 0.3) || (time >= Math.min(...belts.map((one) => one.given)) - 0.01 && time <= Math.min(...belts.map((one) => one.to)) + 3)) return this.look()
    this.ask(time, true)
  }
  /** The television is off, and the browser takes it from the page again. */
  private back() {
    this.heardAt = Date.now()
    this.keys = []
    for (const belt of this.belts.values()) { belt.buffer = null; belt.steps = [] }
    this.ask(this.element!.currentTime, false, true)
  }
  private ask(time: number, isJump: boolean, isNew = false) {
    clearTimeout(this.retime)
    this.turn++
    this.from = time
    this.askedAt = Date.now()
    this.hasEnd = false
    this.asked = time + Math.min(AHEAD, Math.max(6, MOST / this.weight)) * this.room
    for (const belt of this.belts.values()) {
      belt.steps = belt.steps.filter((one) => 'type' in one)
      if (isJump) belt.steps.push({ from: 0, to: Infinity })
      belt.to = belt.given = time
      belt.fullAt = null
    }
    this.tell({ seek: time, turn: this.turn, until: this.asked, isNew, delay: this.delay })
    this.move()
  }

  /** Sees to it that there's always something to play, and that what was played long ago goes. */
  private look() {
    const { element, source } = this
    if (this.isOver || !element || !source || !element.readyState || source.readyState === 'closed') return
    this.reach()
    const time = element.currentTime, belts = [...this.belts.values()], range = this.range(time)
    if (!range) for (const belt of belts) belt.fullAt = null
    for (const belt of belts) if (belt.buffer && !belt.buffer.updating && belt.steps.length) this.next(belt)
    if (this.isOver || !belts.every((one) => one.buffer && !one.buffer.updating && (!one.steps.length || one.fullAt != null))) return
    const { buffered } = element, end = range?.[1] ?? time, given = Math.min(...belts.map((one) => one.given))
    // The browser may throw away what it hasn't played yet when it's short of memory. What's still missing after it was asked for again isn't in the film.
    const isMissing = given > end + (range ? 1.5 : 1), wasAsked = Math.abs(end - this.from) < 0.5 && Date.now() - this.askedAt < 20_000
    if (end - time < 0.3) for (let i = 0; i < buffered.length; i++) {
      // A film can begin a moment after its start, and a picture a moment after the place it was asked for.
      const start = buffered.start(i)
      if (start > end) { if (start < end + (range ? 0.5 : 2) || (isMissing && wasAsked)) { element.currentTime = start + 0.001; return } break }
    }
    if (isMissing && !wasAsked && (!range || (end - time < 8 && source.streaming !== false))) return this.ask(end, !range)
    if (!range) return
    const behind = Math.min(40, Math.max(8, MOST / 2 / this.weight))
    const to = this.past(time - behind)
    if (buffered.start(0) < to - behind / 2) { for (const belt of belts) belt.steps.unshift({ from: 0, to }); for (const belt of belts) this.next(belt) }
  }
}
