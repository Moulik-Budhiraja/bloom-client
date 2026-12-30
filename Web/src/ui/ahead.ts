// Fetches what might be opened next, so that it's there by the time it is: first what belongs to the title under the pointer or a finger, then to what's on the screen, then the places in the bar, and then whatever is further along.
import { resumePosition } from '../api/item'
import type { Item, ItemsResult } from '../api/types'
import { playback } from '../player/playback'
import { warm } from '../player/film'
import { client, current } from '../state/accounts'
import { devices, visibleLibraries } from '../state/app'
import { canHover } from '../state/device'
import { fetchLibrary, listKey, shapeIn, usualOptions, type LibraryQuery } from '../state/library'
import { PAGE } from '../state/paged'
import { fetchAhead, have, keyFor, pressing, store } from '../state/pages'
import { libraryOptions, settings } from '../state/preferences'
import { favoritesRequest, requestFor, suggestionsRequest, titlesRequest, type TitleData } from '../state/requests'
import { artOf, behind, behindAtFirst, hasOnlyCover, logo, pixels, poster, RATIOS, shapeOf, type AnyArt, type Shape } from './art'
import { frostOf } from './frost'
import { metrics } from './metrics'
import { fetchPicture, wasSeen } from './picture'

/** What's on the screen comes first, then where the bar leads, then the rest, and then what the server is slow with. */
const SHOWN = 0, PLACES = 1, FURTHER = 2, LAST = 3
type Rank = typeof SHOWN | typeof PLACES | typeof FURTHER | typeof LAST
interface Step { id: string; rank: Rank; order: number; /** Answers with false when it came to nothing. */ work: () => Promise<unknown> }

/** What's ready is looked after for twenty minutes. After that nobody is looking. */
const EVERY = 150_000, ROUNDS = 8
/** A page that slides in has the screen to itself first. */
const SETTLED = canHover ? 0 : 300
const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))
/** Where the pointer is. */
let spot = { x: 0, y: 0 }
window.addEventListener('pointermove', ({ clientX: x, clientY: y }) => { spot = { x, y } }, { passive: true, capture: true })

export class Ahead {
  private steps = new Map<string, Step>()
  private done = new Map<string, number>()
  private orders = 0
  private running = 0
  private starting = 0
  /** Covers for later, and those that the next bit of scrolling shows. */
  private covers = new Set<string>()
  private soon = new Set<string>()
  private loading = 0
  /** How many covers are fetched at a time. */
  private lanes = 2
  /** How many films are being opened. Their first seconds need the server more than anything else that's done here. */
  private opening = 0
  /** How many titles that someone reaches for are on their way. */
  private reaching = 0
  private isResting = false
  private isAway = false
  private pointed: { id: string; stop: AbortController } | null = null
  /** What Play would start on the page that's open. */
  private opened: { item: Item } | null = null
  /** What the home page has to carry on with, the likeliest first. */
  private offered: Item[] = []
  private keeping = new AbortController()
  private leaving = 0
  private pressing = 0

  /** Whether someone asked for less to be fetched, or has a connection that can't take more. */
  private get isSaving() { const line = (navigator as any).connection; return !!line?.saveData || /2g/.test(line?.effectiveType ?? '') }
  /** Whether what's fetched may have to be paid for. Then only what's on the screen and just beside it is. Safari doesn't say, so there a phone that isn't at home counts as one that does. */
  private get mayCost() { const line = (navigator as any).connection; return this.isSaving || (line?.type ? line.type === 'cellular' : !canHover && !playback.isAtHome()) }
  private get likely(): Item | undefined { return this.opened?.item ?? this.offered[0] }
  private get canPlayHere() { return !devices.target.peek() }

  /** Says whether it was only a finger that began to scroll. */
  private sure = (_isSure: boolean) => {}

  constructor() { pressing.subscribe((count) => { if (!count && this.steps.size + this.soon.size + this.covers.size) this.start() }) }

  /** Someone else is here, or the server has something new. */
  reset() {
    this.steps.clear(); this.done.clear(); this.covers.clear(); this.soon.clear()
    this.pointed?.stop.abort(); this.pointed = null
    this.keeping.abort()
    this.release()
  }
  /** A video needs the server and the connection for itself. */
  rest(isOn: boolean) {
    if (this.isResting === isOn) return
    this.isResting = isOn
    if (isOn) { this.keeping.abort(); clearTimeout(this.leaving); this.release() } else { this.start(); this.again() }
  }

  // MARK: The line

  private add(id: string, rank: Rank, work: Step['work']) {
    if (Date.now() - (this.done.get(id) ?? -Infinity) < 900_000) return
    const known = this.steps.get(id)
    if (known) { if (rank < known.rank) known.rank = rank; return }
    this.steps.set(id, { id, rank, order: ++this.orders, work })
    this.start()
  }
  /** Waits for a moment of quiet, so that what's coming onto the screen gets the server first. */
  private start() { this.starting ||= window.setTimeout(() => { this.starting = 0; this.pump(); this.load() }, 200) }
  private pump() {
    // One page keeps the server busy. Two at once take twice as long, and so would the one that someone opens meanwhile.
    while (!this.running && !this.reaching && !this.isResting && !this.opening && !pressing.peek()) {
      let next: Step | undefined
      for (const one of this.steps.values()) if (!next || one.rank < next.rank || (one.rank === next.rank && one.order < next.order)) next = one
      if (!next || (next.rank !== SHOWN && this.isSaving) || (next.rank >= FURTHER && this.mayCost)) return
      const { id, work } = next
      this.steps.delete(id)
      this.done.set(id, Date.now())
      this.running++
      work().catch(() => false).then((found) => { if (found === false) this.done.delete(id); this.running--; this.pump() })
    }
  }
  /** Covers go to the browser's own store, after everything that's on the screen. One that the server has to make from the whole poster takes it a while, and more at a time only make the ones on the screen wait. Those that it made before come quickly. */
  private load() {
    while (this.loading < this.lanes && !this.isResting && !this.opening && !pressing.peek()) {
      const line = this.soon.size ? this.soon : this.covers, url: string | undefined = line.values().next().value
      if (!url || (line === this.covers && this.mayCost)) return
      line.delete(url)
      if (wasSeen(url)) continue
      this.loading++
      const begun = performance.now()
      fetchPicture(url, false).then(() => { this.loading--; this.lanes = performance.now() - begun < 150 ? Math.min(6, this.lanes + 1) : 2; this.load() })
    }
  }

  // MARK: Titles

  shown(item: Item) { if (requestFor(item)) this.add(`page/${item.Id}`, SHOWN, () => this.page(item, false)) }
  hidden(item: Item) { const step = this.steps.get(`page/${item.Id}`); if (step) step.rank = FURTHER }

  /** Covers that aren't on the screen yet, and with `pages` what opens from them. */
  further(items: Item[], shape: Shape, width: number, pages = false) {
    const owner = client.peek()
    if (!owner || this.isSaving) return
    for (const item of items) { const { url } = artOf(item, shape, owner, width) ?? {}; if (url && !wasSeen(url)) this.covers.add(url) }
    if (pages) for (const item of items) if (requestFor(item)) this.add(`page/${item.Id}`, FURTHER, () => this.page(item, false))
    this.start()
  }

  /** The browser itself only fetches a cover once it's on the screen, as every row and page scrolls by itself. The ones that were last asked for are fetched first, as that's where someone is. */
  near(cards: { item: Item; shape?: Shape; width?: number }[], isLast = false) {
    const owner = client.peek()
    if (!owner || this.isSaving) return
    const asked: string[] = []
    for (const { item, shape = shapeOf(item), width = metrics.peek().poster } of cards) { const { url } = artOf(item, shape, owner, pixels(width)) ?? {}; if (url && !wasSeen(url)) asked.push(url) }
    const all = [...new Set(isLast ? [...this.soon, ...asked] : [...asked, ...this.soon])]
    this.soon = new Set(all.slice(0, 240))
    // What was scrolled past long ago can wait.
    for (const url of all.slice(240)) this.covers.add(url)
    this.start()
  }
  /** The page of a title that someone is about to open. Nothing else is begun until it's in. */
  private async next(item: Item, isSure: Promise<boolean> | boolean = true) {
    this.reaching++
    try { await this.page(item, true, isSure) } finally { if (!--this.reaching) this.start() }
  }
  /** Has what's on a page here, and the pictures of its first screen. Someone reaches for one that's next, and a moment later that's for sure. */
  private async page(item: Item, isNext: boolean, isSure: Promise<boolean> | boolean = true) {
    const owner = client.peek(), request = requestFor(item)
    if (!owner || !request) return
    if (!await have(request, owner, isNext)) return false
    // Someone is about to open it. Then the copy from last time will do for a start, but a fresh one is better.
    const fresh = isNext ? fetchAhead(request, owner, undefined, true) : null, isTitle = ['Movie', 'Series', 'Episode'].includes(item.Type ?? '')
    if (!isTitle || this.isSaving || client.peek() !== owner) return fresh
    const full = this.titleOf(item)?.item ?? item, address = (art: AnyArt | null) => art?.url ?? null, first = address(behindAtFirst(full, owner))
    await Promise.all([first, settings.peek().showsLogos ? address(logo(full, owner)) : null, hasOnlyCover(full, owner) ? address(poster(full, owner, 900)) : null].map((url) => (url ? fetchPicture(url, true, isNext) : null)))
    // The one that fills the window is ten times as big, so it's only for what someone reaches for.
    if (isNext && first && await isSure) { frostOf(first); const whole = address(behind(full, owner)); if (whole) await fetchPicture(whole, true) }
    return fresh
  }
  private titleOf = (item: Item) => store.get<TitleData>(keyFor(`title/${item.Id}`))
  /** What Play would start. For a show that's an episode, which its page knows. */
  private targetOf(item: Item): Item | null { return item.Type === 'Series' ? this.titleOf(item)?.upNext ?? null : item }

  // MARK: What someone reaches for

  /** The pointer rests on a title. What's needed to open it comes before everything else, and playing it is next. */
  point(item: Item, plays = false) {
    if (this.isResting || this.pointed?.id === item.Id) return
    this.pointed?.stop.abort()
    const stop = new AbortController()
    this.pointed = { id: item.Id, stop }
    ;(async () => {
      // Passing over it on the way to something else isn't interest. A pointer that's about to click slows down.
      let from
      do { from = spot; await wait(55); if (stop.signal.aborted) return } while (Math.hypot(spot.x - from.x, spot.y - from.y) > 40)
      const knownTarget = this.targetOf(item)
      if (plays && knownTarget) {
        // Direct-play card: start opening immediately in parallel with page prep.
        this.getReady(knownTarget, true)
        await this.next(item)
        return
      }
      const page = this.next(item)
      if (item.Type === 'Series') await page
      const target = this.targetOf(item)
      if (!target || stop.signal.aborted) return
      this.getReady(target, false)
      await wait(70)
      if (!stop.signal.aborted) this.getReady(target, true)
    })()
  }
  leave(item: Item) {
    if (this.pointed?.id !== item.Id) return
    this.pointed.stop.abort()
    this.pointed = null
    // Back to what the page's own button plays, or to nothing.
    this.settle(1000)
  }
  /** The pointer is over an explicit Play control (button, song row, tray card). */
  hoverPlay(item: Item, isOver: boolean, whilePlaying = false) {
    const key = `play/${item.Id}`
    if (!isOver) {
      if (this.pointed?.id === key) { this.pointed.stop.abort(); this.pointed = null }
      if (!whilePlaying) this.settle(1000)
      return
    }
    if ((!whilePlaying && this.isResting) || this.pointed?.id === key) return
    const target = this.targetOf(item)
    if (!target || !this.canPlayHere) return
    this.pointed?.stop.abort()
    const stop = new AbortController()
    this.pointed = { id: key, stop }
    ;(async () => {
      await wait(40)
      if (stop.signal.aborted || !this.canPlayHere) return
      if (!whilePlaying) { clearTimeout(this.leaving); this.keeping.abort() }
      this.prepare(target, !this.isSaving, whilePlaying)
    })()
  }
  /** A pointer or finger is down on an explicit Play control. */
  pressPlay(item: Item, whilePlaying = false) {
    if ((!whilePlaying && this.isResting) || !this.canPlayHere) return
    const target = this.targetOf(item)
    if (!target) return
    if (!whilePlaying) { clearTimeout(this.leaving); this.keeping.abort() }
    this.prepare(target, !this.isSaving, whilePlaying)
    if (!whilePlaying) this.settle(5000)
  }
  /** A finger or mouse is down on a title, which opens it or plays it when it's let go. */
  press(item: Item, plays: boolean, pointerType = 'touch') {
    if (this.isResting) return
    this.release()
    const target = plays ? this.targetOf(item) : null
    if (plays && pointerType === 'mouse' && target) {
      // A mouse click-down on a direct-play card is unambiguous intent — open immediately.
      this.getReady(target, true)
      this.settle(5000)
      return
    }
    this.next(item, new Promise((resolve) => { this.sure = resolve }))
    if (target) this.getReady(target, false)
    // Scrolling begins with a finger on something as well.
    this.pressing = window.setTimeout(() => { this.sure(true); if (target) { this.getReady(target, true); this.settle(5000) } }, 70)
  }
  release() { clearTimeout(this.pressing); this.sure(false) }

  // MARK: What's likely to be played

  /** A title's page is open, where playing it is the most likely thing to happen. Answers with what to do when it closes, which comes after the next one has opened. Both can be about the same episode. */
  open(item: Item): () => void {
    const mine = this.opened = { item }
    clearTimeout(this.leaving)
    if (SETTLED > 0 && this.canPlayHere && !this.isResting && !this.isAway) this.prepare(item, false)
    this.keep(SETTLED ? 150 : 0)
    return () => { if (this.opened === mine) { this.opened = null; this.settle(1000) } }
  }
  /** The home page came to the front with these to carry on with, or went away. */
  offer(items: Item[]) { this.offered = items; if (!this.opened) this.settle() }
  /** What was ready may be gone. */
  again() { if (this.likely && !this.isAway && !this.isResting) this.settle() }
  /** Nothing is kept open for a tab that nobody sees. */
  away(isOn: boolean) { if (this.isAway === isOn) return; this.isAway = isOn; if (isOn) { this.keeping.abort(); playback.closeReady() } else this.again() }

  private getReady(target: Item, opens: boolean) {
    if (!this.canPlayHere) return
    if (opens && !this.isSaving) { clearTimeout(this.leaving); this.keeping.abort() }
    this.prepare(target, opens && !this.isSaving)
  }
  private async prepare(target: Item, opens: boolean, afterThis = false) {
    const job = playback.getReady(target, opens, afterThis)
    if (!opens || !job) return
    this.opening++
    await Promise.race([job, wait(4000)])
    this.opening--
    this.start()
  }
  private settle(delay = SETTLED) { clearTimeout(this.leaving); if (this.likely) this.keep(delay); else { this.keeping.abort(); this.drop() } }
  private async keep(delay: number) {
    this.keeping.abort()
    const { signal } = this.keeping = new AbortController()
    if (delay) await wait(delay)
    for (let round = 0; round < ROUNDS; round++) {
      const target = this.likely
      if (signal.aborted || !target || this.isResting || this.isAway || !this.canPlayHere) return
      // On the home page nobody has shown any interest yet, so away from home its film isn't read.
      this.prepare(target, !this.isSaving && (!!this.opened || playback.isAtHome()))
      if (!this.opened) { await wait(300); if (signal.aborted) return; for (const other of this.offered.slice(1)) playback.getReady(other, false) }
      await wait(EVERY)
    }
    if (!signal.aborted) playback.closeReady()
  }
  /** A film that's open but not playing takes memory, so it's let go once it's no longer likely to be played. */
  private drop() { clearTimeout(this.leaving); this.leaving = window.setTimeout(() => { if (!this.likely && !this.isResting) playback.closeReady() }, 4000) }

  // MARK: The places in the bar

  /** The first part of each library with its covers, and the favourites. */
  places() {
    const owner = client.peek(), account = current.peek()?.userId
    if (!owner || !account) return
    for (const library of visibleLibraries.peek()) {
      const options = libraryOptions(`${account}/${library.Id}`) ?? usualOptions(library)
      if (library.CollectionType === 'livetv' || options.sort === 'random') continue
      this.add(`library/${library.Id}`, PLACES, async () => {
        const asked: LibraryQuery = { library, options, tab: 'Albums' }, request = { key: listKey(asked), fetch: () => fetchLibrary(asked, owner, 0, PAGE) }
        if (!await fetchAhead(request, owner, 600)) return false
        const found = client.peek() === owner ? store.get<ItemsResult>(keyFor(request.key))?.Items ?? [] : []
        if (!found.length) return
        const { poster: width, gap, width: across, height } = metrics.peek(), shape = shapeIn(asked) ?? shapeOf(found[0]), seen = Math.ceil(across / (width + gap)) * Math.ceil(height / (width / RATIOS[shape]))
        // The first screen of it is worth more than what's far along the home page.
        this.near(found.slice(0, seen).map((item) => ({ item, shape, width })), true)
        this.further(found.slice(seen), shape, pixels(width))
      })
    }
    this.add('favorites', PLACES, () => have(favoritesRequest, owner))
    this.add('titles', PLACES, () => have(titlesRequest, owner))
    // The server takes three seconds to make up what the search page starts with, and is slow with everything else meanwhile.
    this.add('suggestions', LAST, () => have(suggestionsRequest, owner))
    // The program that reads films takes a moment to begin as well.
    this.add('film', PLACES, async () => warm())
  }
}
export const ahead = new Ahead()
/** What there is to carry on with, the likeliest first. */
export const placesOf = (items: Item[]) => items.map((one) => `${one.Id} ${resumePosition(one)}`).join()

// MARK: What's on the screen

const cards = new WeakMap<Element, { item: Item; timer: number }>()
const seen = new Set<Element>()
let watcher: IntersectionObserver | null = null
/** Has what opens from a card ready once it has been on the screen for a moment. Answers how to stop. */
export function follow(card: Element, item: Item): () => void {
  if (typeof IntersectionObserver === 'undefined') return () => {}
  watcher ??= new IntersectionObserver((all) => {
    for (const { target, isIntersecting } of all) {
      const one = cards.get(target)
      if (!one) continue
      clearTimeout(one.timer)
      if (isIntersecting) { seen.add(target); one.timer = window.setTimeout(() => ahead.shown(one.item), 300) } else { seen.delete(target); ahead.hidden(one.item) }
    }
  })
  cards.set(card, { item, timer: 0 })
  watcher.observe(card)
  return () => { clearTimeout(cards.get(card)?.timer); cards.delete(card); seen.delete(card); watcher!.unobserve(card); ahead.hidden(item) }
}
/** The connection is back, so what came to nothing without it is worth another try. */
export function lookAgain() { ahead.places(); for (const card of seen) { const one = cards.get(card); if (one) ahead.shown(one.item) } }
