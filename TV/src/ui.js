// Pages made of lines, one of which has focus. Up and down go between lines, left and right along them.
import { find, load } from './art.js'
import { arrive, decoded, move } from './motion.js'

export function h(name, className, ...children) {
  const el = document.createElement(name)
  if (className) el.className = className
  add(el, children)
  return el
}
export function add(el, children) {
  for (const child of children) {
    if (child == null || child === false) continue
    if (Array.isArray(child)) add(el, child)
    else el.appendChild(typeof child === 'object' ? child : document.createTextNode(String(child)))
  }
  return el
}
export function put(el, ...children) {
  el.textContent = ''
  return add(el, children)
}

const ICONS = {
  play: '<path class="solid" d="M6 3.8v16.4c0 .9 1 1.5 1.8 1l13-8.2c.7-.4.7-1.5 0-2l-13-8.2C7 2.3 6 2.9 6 3.8z"/>',
  pause: '<rect class="solid" x="6" y="4.5" width="4.2" height="15" rx="1.2"/><rect class="solid" x="13.8" y="4.5" width="4.2" height="15" rx="1.2"/>',
  search: '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
  again: '<path d="M4 10a8 8 0 1 1 .6 5M4 4v6h6"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  heart: '<path d="M12 20s-7.5-4.6-7.5-10.2A4.3 4.3 0 0 1 12 7a4.3 4.3 0 0 1 7.5 2.8C19.5 15.4 12 20 12 20z"/>',
  next: '<path d="M9 5l7 7-7 7"/>',
}
export function icon(name) {
  const el = h('span', `icon ${name}`)
  el.innerHTML = `<svg viewBox="0 0 24 24">${ICONS[name]}</svg>`
  return el
}

/** A picture that fades in, over the title's name while there's none. `wanted` is what `art.js` gives. Off the screen, which `isSeen` tells, it's just there: the TV has enough to do. */
export function picture(wanted, width, name, isSeen) {
  const el = h('div', 'picture')
  const none = () => { if (name) el.appendChild(h('b', '', name)) }
  const show = (url) => {
    if (!url) return none()
    const image = h('img')
    el.cancel = load(image, url, () => { if (isSeen && !isSeen()) image.classList.add('on', 'now'); else decoded(image, () => image.classList.add('on')) }, () => { image.remove(); none() })
    el.insertBefore(image, el.firstChild)
  }
  const url = find(wanted, width)
  if (url && url.then) url.then((found) => { if (!el.isGone) show(found) }); else show(url)
  return el
}
/** Takes a card away, and stops waiting for its picture. */
function discard(card) { giveUp(card); card.remove() }
function giveUp(card) { const pic = card.firstChild; pic.isGone = true; if (pic.cancel) pic.cancel() }

const near = (list, x) => list.reduce((best, el, i) => (Math.abs(middle(el) - x) < Math.abs(middle(list[best]) - x) ? i : best), 0)
const middle = (el) => { const box = el.getBoundingClientRect(); return box.left + box.width / 2 }

/** Words and symbols that do something, side by side. */
export class Buttons {
  /** `list` has `{ el, run, isOn }`. With `keeps`, coming back goes to the one that's on. */
  constructor(list, className = '', label) {
    this.strip = h('div', 'strip')
    this.el = h('div', `buttons ${className}`, label ? h('span', 'label', label) : null, h('div', 'clip', this.strip))
    this.set(list)
  }
  set(list) {
    this.list = list.filter(Boolean)
    // At first it stands at the one that's on.
    const at = this.at == null ? this.list.findIndex((b) => b.isOn && b.isOn()) : this.at, hadFocus = this.hasFocus
    put(this.strip, this.list.map((x) => x.el))
    this.at = Math.max(0, Math.min(at, this.list.length - 1))
    if (hadFocus) { this.hasFocus = false; this.focus() }
  }
  get isReady() { return this.list.length > 0 }
  focus(x) {
    if (x != null && !this.hasFocus) {
      const on = this.list.findIndex((b) => b.isOn && b.isOn())
      this.at = on >= 0 ? on : near(this.list.map((b) => b.el), x)
    }
    this.blur()
    this.hasFocus = true
    const button = this.list[this.at]
    button.el.classList.add('f')
    const width = this.strip.parentNode.offsetWidth, last = this.list[this.list.length - 1].el
    const over = Math.min(button.el.offsetLeft + button.el.offsetWidth + 60, last.offsetLeft + last.offsetWidth) - width
    this.shift = Math.max(0, Math.min(Math.max(this.shift || 0, over), button.el.offsetLeft - 60))
    move(this.strip, -this.shift, 0)
    if (button.focused) button.focused()
  }
  blur() { this.hasFocus = false; for (const b of this.list) b.el.classList.remove('f') }
  /** Marks the ones that are on. */
  refresh() { for (const b of this.list) if (b.isOn) b.el.classList.toggle('on', !!b.isOn()) }
  get x() { return middle(this.list[this.at].el) }
  key(key) {
    if (key === 'ok') { this.list[this.at].run(); return true }
    const to = this.at + (key === 'left' ? -1 : key === 'right' ? 1 : 0)
    if (to === this.at) return false
    if (to >= 0 && to < this.list.length) { this.at = to; this.focus() }
    return true
  }
}
export const button = (text, run, isOn) => ({ el: h('div', 'button', text), run, isOn })

export const SHAPES = {
  poster: { height: 1.5, columns: [7, 6, 5] },
  wide: { height: 9 / 16, columns: [4, 3, 3] },
  square: { height: 1, columns: [7, 6, 5] },
  still: { height: 9 / 16, columns: [4, 3, 3] },
  person: { height: 1.5, columns: [7, 7, 7] },
}
const WIDTH = 1740, GAP = 43
/** How wide a card is. Wide ones are a little narrower than a third, so that the next one shows. */
export function cardSize(shape, size) {
  const { height, columns } = SHAPES[shape], n = columns[size]
  const gap = shape === 'poster' || shape === 'square' ? GAP : 36
  const width = shape === 'wide' || shape === 'still' ? [432, 504, 548][size] : Math.floor((WIDTH - gap * (n - 1)) / n)
  return { width, height: Math.round(width * height), gap, columns: shape === 'wide' || shape === 'still' ? 3 : n }
}

/** `old` is the card this title had before. Its picture stays on the screen when it's the same one. */
function makeCard(line, i, old) {
  const item = line.items[i], { width, height } = line.size
  const el = h('div', `card ${line.shape}`)
  el.style.width = `${width}px`
  if (!item) { const blank = h('div', 'picture'); blank.style.height = `${height}px`; return add(el, [blank]) }
  const view = line.draw(item), keeps = old && old.view && JSON.stringify([old.view.picture, old.view.title]) === JSON.stringify([view.picture, view.title])
  const pic = keeps ? old.firstChild : picture(view.picture, width * 1.05, view.title, () => line.sees(line.items.findIndex((x) => x && x.Id === item.Id)))
  if (keeps) Array.from(pic.children).forEach((x) => { if (/^(progress|seen)$/.test(x.className)) x.remove() })
  el.view = view
  pic.style.height = `${height}px`
  if (view.progress > 0 && view.progress < 1) { const bar = h('i'); bar.style.width = `${view.progress * 100}%`; pic.appendChild(h('div', 'progress', bar)) }
  if (view.isPlayed) pic.appendChild(h('div', 'seen', icon('check')))
  return add(el, [pic, h('div', 'words', h('p', 'name', view.title), h('p', 'line', view.line || ' '), view.text ? h('p', 'text', view.text) : null)])
}
/** The cards there are, by title, while a line gets new items. Those that show the same as before stay as they are. */
function keepCards(line) {
  const old = new Map()
  line.cards.forEach((el, i) => { const item = line.items[i]; if (item && el.view && !old.has(item.Id)) old.set(item.Id, el); else discard(el) })
  line.cards.clear()
  return old
}
/** The card for a place: the one it had, or a new one that fades in when others were there before. */
function cardAt(line, i, old) {
  const item = line.items[i], had = old && item && old.get(item.Id)
  if (had) {
    old.delete(item.Id)
    if (JSON.stringify(had.view) === JSON.stringify(line.draw(item))) return had
    const el = makeCard(line, i, had)
    if (had.firstChild) discard(had); else had.remove()
    return el
  }
  const el = makeCard(line, i)
  return old ? arrive(el) : el
}
const captionHeight = (hasText) => (hasText ? 200 : 86)

/** Draws the cards around the one with focus. While that one is there already the rest waits for the next frame, so that focus moves at once. */
function renderAround(line) {
  if (!line.cards.has(line.at)) return line.render()
  if (line.isWaiting) return
  line.isWaiting = true
  requestAnimationFrame(() => { line.isWaiting = false; if (line.el.parentNode) line.render() })
}

/** A row of cards under a heading. Only the ones near the screen exist. */
export class Row {
  /** `draw` turns an item into `{ picture, title, line, text, progress, isPlayed }`. */
  constructor({ title, head, items, shape, size = 1, draw, open, hold, focused, hasText }) {
    Object.assign(this, { shape, draw, open, hold, focused, hasText, at: 0, shift: 0, cards: new Map() })
    this.size = cardSize(shape, size)
    this.track = h('div', 'track')
    this.track.style.height = `${this.size.height + captionHeight(hasText)}px`
    this.el = h('div', 'row', title ? h('h2', '', title) : null, head, this.track)
    this.set(items || [])
  }
  get step() { return this.size.width + this.size.gap }
  set(items) {
    const id = this.items && this.items[this.at] && this.items[this.at].Id
    if (this.items && JSON.stringify(items) === JSON.stringify(this.items)) return
    const old = this.items && keepCards(this)
    this.items = items
    const again = items.findIndex((x) => x.Id === id)
    this.at = again >= 0 ? again : Math.min(this.at, Math.max(0, items.length - 1))
    this.place()
    this.render(old)
    if (old) old.forEach(discard)
    if (this.hasFocus && items.length) this.focus()
  }
  /** Stops waiting for pictures. */
  release() { this.cards.forEach(giveUp) }
  get isReady() { return this.items.length > 0 }
  sees(i) { const x = i * this.step - this.shift; return x > -this.step && x < 1920 }
  /** Puts an item at the start of what's seen. */
  startAt(i) { if (i > 0) { this.at = i; this.shift = this.step * i; this.place(true); this.render() } }
  render(old) {
    const from = Math.floor(this.shift / this.step) - 2, to = from + Math.ceil(1920 / this.step) + 5
    this.cards.forEach((el, i) => { if (i < from || i > to) { discard(el); this.cards.delete(i) } })
    for (let i = Math.max(0, from); i <= Math.min(to, this.items.length - 1); i++) {
      if (this.cards.has(i)) continue
      const el = cardAt(this, i, old)
      el.style.left = `${i * this.step}px`
      this.cards.set(i, el)
      if (el.parentNode !== this.track) this.track.appendChild(el)
    }
  }
  place(isAtOnce) {
    const start = this.at * this.step
    if (start < this.shift) this.shift = start
    if (start + this.size.width > this.shift + WIDTH) this.shift = start + this.size.width - WIDTH
    this.track.classList.toggle('still', !!isAtOnce)
    move(this.track, -this.shift, 0)
  }
  focus(x) {
    if (x != null && !this.hasFocus && !this.wasHere) {
      const i = Math.round((x - 90 + this.shift - this.size.width / 2) / this.step)
      this.at = Math.max(0, Math.min(this.items.length - 1, i))
    }
    this.wasHere = true
    this.blur()
    this.hasFocus = true
    this.place()
    renderAround(this)
    this.cards.get(this.at).classList.add('f')
    if (this.focused) this.focused(this.items[this.at], this.items[this.at + 1])
  }
  blur() { this.hasFocus = false; this.cards.forEach((el) => el.classList.remove('f')) }
  get x() { return 90 + this.at * this.step - this.shift + this.size.width / 2 }
  key(key) {
    const item = this.items[this.at]
    if (key === 'ok') { this.open(item); return true }
    if (key === 'hold') { (this.hold || this.open)(item); return true }
    const to = this.at + (key === 'left' ? -1 : key === 'right' ? 1 : 0)
    if (to === this.at) return false
    if (to >= 0 && to < this.items.length) { this.at = to; this.focus() }
    return true
  }
}

/** Many cards in rows, fetched a page at a time and only drawn near the screen. */
export class Grid {
  constructor({ shape, size = 1, draw, open, hold, focused, need }) {
    Object.assign(this, { shape, draw, open, hold, focused, need, at: 0, cards: new Map(), items: [], count: 0 })
    this.size = cardSize(shape, size)
    this.el = h('div', 'grid')
    this.top = 0
  }
  release() { this.cards.forEach(giveUp) }
  get isReady() { return this.count > 0 }
  sees(i) { return Math.abs(Math.floor(i / this.columns) - Math.floor(this.at / this.columns)) < 2 }
  get columns() { return this.size.columns }
  get pitch() { return this.size.height + captionHeight() + 51 }
  /** `items` can have holes, which `need` fills. */
  set(items, count) {
    const old = keepCards(this)
    this.items = items
    this.count = count
    this.at = Math.min(this.at, Math.max(0, count - 1))
    this.el.style.height = `${Math.ceil(count / this.columns) * this.pitch}px`
    this.render(old)
    old.forEach(discard)
    if (this.hasFocus && count) this.focus()
  }
  /** Draws again what a page of items brought. */
  fill(from, to) {
    const old = new Map()
    this.cards.forEach((el, i) => {
      if (i < from || i >= to) return
      if (el.view && this.items[i]) old.set(this.items[i].Id, el); else discard(el)
      this.cards.delete(i)
    })
    this.render(old)
    old.forEach(discard)
    if (this.hasFocus) this.cards.get(this.at).classList.add('f')
  }
  render(old) {
    const row = Math.floor(this.at / this.columns), from = Math.max(0, (row - 2) * this.columns), to = Math.min(this.count, (row + 4) * this.columns)
    this.cards.forEach((el, i) => { if (i < from || i >= to) { discard(el); this.cards.delete(i) } })
    for (let i = from; i < to; i++) {
      if (this.cards.has(i)) continue
      if (!this.items[i] && this.need) this.need(i)
      const el = cardAt(this, i, old)
      el.style.left = `${(i % this.columns) * (this.size.width + this.size.gap)}px`
      el.style.top = `${Math.floor(i / this.columns) * this.pitch}px`
      this.cards.set(i, el)
      if (el.parentNode !== this.el) this.el.appendChild(el)
    }
  }
  /** Where the focused row starts and ends, for the page to scroll to. */
  get part() { const top = Math.floor(this.at / this.columns) * this.pitch; return { top, bottom: top + this.pitch - 30, isFirst: this.at < this.columns } }
  focus(x) {
    if (x != null && !this.hasFocus && this.at < this.columns) {
      this.at = Math.max(0, Math.min(this.count - 1, this.columns - 1, Math.round((x - 90 - this.size.width / 2) / (this.size.width + this.size.gap))))
    }
    this.blur()
    this.hasFocus = true
    renderAround(this)
    this.cards.get(this.at).classList.add('f')
    const item = this.items[this.at]
    if (item && this.focused) this.focused(item, this.items[this.at + 1])
  }
  blur() { this.hasFocus = false; this.cards.forEach((el) => el.classList.remove('f')) }
  get x() { return 90 + (this.at % this.columns) * (this.size.width + this.size.gap) + this.size.width / 2 }
  key(key) {
    const item = this.items[this.at], n = this.columns
    if (key === 'ok' || key === 'hold') { if (item) (key === 'hold' && this.hold ? this.hold : this.open)(item); return true }
    let to = this.at
    if (key === 'left' && this.at % n) to--
    if (key === 'right' && this.at % n < n - 1) to++
    if (key === 'up') to -= n
    if (key === 'down') to = Math.floor(this.at / n) < Math.floor((this.count - 1) / n) ? Math.min(this.count - 1, this.at + n) : -1
    if (to < 0) return false
    if (to < this.count && to !== this.at) { this.at = to; this.focus() }
    return true
  }
}

/** What fills the screen. Lines are added from the top down. */
export class Page {
  constructor(className = '') {
    this.scroll = h('div', 'scroll')
    this.el = h('div', `page ${className}`, this.scroll)
    this.lines = []
    this.at = -1
    this.y = 0
    /** Places the page likes to stop at when the line with focus fits there. */
    this.stops = [0]
  }
  add(line, before) {
    const at = before ? this.lines.indexOf(before) : -1
    if (at >= 0) { this.lines.splice(at, 0, line); this.scroll.insertBefore(line.el, before.el); if (this.at >= at) this.at++ } else { this.lines.push(line); this.scroll.appendChild(line.el) }
    return line
  }
  drop(line) {
    const at = this.lines.indexOf(line)
    if (at < 0) return
    this.lines.splice(at, 1)
    if (line.release) line.release()
    line.el.remove()
    if (this.at === at) { this.at = -1; this.focusFirst() } else if (this.at > at) this.at--
  }
  get line() { return this.lines[this.at] }
  focus(line, x) {
    const to = this.lines.indexOf(line)
    if (to < 0 || !line.isReady) return false
    if (this.line && this.line !== line) this.line.blur()
    this.at = to
    line.focus(x)
    this.reveal()
    return true
  }
  /** Focus goes to `preferred`, or else the first line that has something. */
  focusFirst() {
    const line = this.preferred && this.preferred.isReady ? this.preferred : this.lines.find((l) => l.isReady && !l.isBar) || this.lines.find((l) => l.isReady)
    return !!line && this.focus(line)
  }
  reveal() {
    const line = this.line
    if (!line) return
    let top = line.el.offsetTop, bottom = top + line.el.offsetHeight
    if (line.part) { const part = line.part; bottom = top + part.bottom; if (!part.isFirst) top += part.top }
    const stop = this.stops.filter((s) => s <= top && bottom - s <= 1080).pop()
    this.scrollTo(stop == null ? Math.max(0, top - (line.part ? 60 : 96)) : stop)
  }
  scrollTo(y) {
    if (y === this.y) return
    const isFar = Math.abs(y - this.y) > 700
    this.y = y
    move(this.scroll, 0, -y, isFar)
    if (this.scrolled) this.scrolled(y)
  }
  key(key) {
    const line = this.line
    if (!line) return false
    if (line.key(key)) { this.reveal(); return true }
    if (key !== 'up' && key !== 'down') return false
    const x = line.x
    for (let i = this.at + (key === 'up' ? -1 : 1); i >= 0 && i < this.lines.length; i += key === 'up' ? -1 : 1) if (this.lines[i].isReady) { this.focus(this.lines[i], x); return true }
    return true
  }
  // What a page can add: shown(), hidden(), back(), closed()
}

/** A few words in the middle of the screen, with what can be done about it. */
export class Message extends Page {
  constructor(text, list) {
    super('message')
    this.scroll.appendChild(h('h1', '', text))
    this.add(new Buttons(list, 'big'))
  }
}
