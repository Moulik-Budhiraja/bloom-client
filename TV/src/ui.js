// Pages made of lines, one of which has focus. Up and down go between lines, left and right along them.
import { app, top } from './app.js'
import { find, hashOf, load } from './art.js'
import { reuse, soft } from './blur.js'
import { arrive, decoded, move, together } from './motion.js'
import { prefs } from './preferences.js'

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
  minus: '<path d="M5 12h14"/>',
  plus: '<path d="M5 12h14M12 5v14"/>',
  up: '<path d="M12 20V4M5 11l7-7 7 7"/>',
  down: '<path d="M12 4v16M5 13l7 7 7-7"/>',
}
export function icon(name) {
  const el = h('span', `icon ${name}`)
  el.innerHTML = `<svg viewBox="0 0 24 24">${ICONS[name]}</svg>`
  return el
}

/** A picture that comes out of its blur, or fades in over the title's name when there's none. `wanted` is what `art.js` gives. Off the screen, which `isSeen` tells, it's just there: the TV has enough to do. */
export function picture(wanted, width, name, isSeen) {
  const el = h('div', 'picture'), blur = soft(hashOf(wanted))
  if (blur) { el.appendChild(blur); el.blurs = blur }
  // The server may only have been away, and looking for one that it hasn't got again costs nothing.
  const none = () => { el.isHere = true; el.isLost = !!wanted; if (blur) { el.blurs = null; reuse(blur) } if (name) el.appendChild(h('b', '', name)) }
  const show = (url) => {
    if (!url) return none()
    const image = h('img')
    el.cancel = load(image, url, () => { el.isHere = true; if (isSeen && !isSeen()) image.classList.add('on', 'now'); else decoded(image, () => together(() => image.classList.add('on'))) }, () => { image.remove(); none() }, isSeen)
    if (blur) el.appendChild(image); else el.insertBefore(image, el.firstChild)
  }
  const url = find(wanted, width)
  if (url && url.then) url.then((found) => { if (!el.isGone) show(found) }); else show(url)
  return el
}
/** Takes a card away, and stops waiting for its picture. */
function discard(card) { giveUp(card); card.remove(); const pic = card.firstChild; if (pic.blurs) { reuse(pic.blurs); pic.blurs = null } }
/** Draws the cards again whose picture didn't come. */
function askForPictures(line) {
  line.cards.forEach((el, i) => { if (el.firstChild.isLost) { discard(el); line.cards.delete(i) } })
  line.render()
}
function giveUp(card) { const pic = card.firstChild; pic.isGone = true; if (pic.cancel) pic.cancel() }

const near = (list, x) => list.reduce((best, el, i) => (Math.abs(middle(el) - x) < Math.abs(middle(list[best]) - x) ? i : best), 0)
const middle = (el) => { const box = el.getBoundingClientRect(); return box.left + box.width / 2 }

/** Words and symbols that do something, side by side. */
export class Buttons {
  /** `list` has `{ el, run, isOn }`, and `isLabel` for what only says something. */
  constructor(list, className = '', label) {
    this.strip = h('div', 'strip')
    this.el = h('div', `buttons ${className}`, label != null ? h('span', 'label', label) : null, h('div', 'clip', this.strip))
    this.set(list)
  }
  set(list) {
    const all = list.filter(Boolean)
    this.end = all.length ? all[all.length - 1].el : null
    // One that stands apart, at the far end of the line, comes after the others.
    this.list = all.filter((x) => !x.isLabel).concat(this.apart || [])
    // At first it stands at the one that's on.
    const at = this.at == null ? this.list.findIndex((b) => b.isOn && b.isOn()) : this.at, hadFocus = this.hasFocus
    put(this.strip, all.map((x) => x.el))
    this.at = Math.max(0, Math.min(at, this.list.length - 1))
    if (hadFocus) { this.hasFocus = false; this.focus() }
  }
  get isReady() { return this.list.length > 0 }
  focus(x) {
    if (x != null && !this.hasFocus) {
      const on = this.list.findIndex((b) => b.isOn && b.isOn())
      this.at = on >= 0 ? on : this.nearest(this.list, x)
    }
    this.blur()
    this.hasFocus = true
    const button = this.list[this.at]
    button.el.classList.add('f')
    this.bring(button)
    if (button.focused) button.focused()
  }
  nearest(list, x) { return near(list.map((b) => b.el), x) }
  /** Moves the line along until one of them is in sight, with some of what's next to it. */
  bring(button) {
    if (button === this.apart) return
    const before = this.shift || 0
    // The first one is always in sight. Measuring makes the TV lay out the whole page, which is a lot while one opens.
    if (this.at === 0) this.shift = 0
    else {
      const width = this.strip.parentNode.offsetWidth, all = this.end.offsetLeft + this.end.offsetWidth
      const over = Math.min(button.el.offsetLeft + button.el.offsetWidth + this.room, all) - width
      this.shift = Math.max(0, Math.min(Math.max(before, over), Math.max(0, button.el.offsetLeft - this.room)))
    }
    if (this.shift !== before) move(this.strip, -this.shift, 0)
  }
  get room() { return 60 }
  blur() { this.hasFocus = false; for (const b of this.list) b.el.classList.remove('f') }
  /** Marks the ones that are on. */
  refresh() { for (const b of this.list) if (b.isOn) b.el.classList.toggle('on', !!b.isOn()) }
  get x() { return middle(this.list[this.at].el) }
  /** What holding OK does, for those that have something. */
  get hold() { const button = this.list[this.at]; return button && button.hold }
  key(key) {
    if (key === 'hold' && this.hold) { this.hold(); return true }
    if (key === 'ok') { this.list[this.at].run(); return true }
    const to = this.at + (key === 'left' ? -1 : key === 'right' ? 1 : 0)
    if (to === this.at) return false
    if (to >= 0 && to < this.list.length) { this.at = to; this.focus() }
    return true
  }
}
export const button = (text, run, isOn) => ({ el: h('div', 'button', text), run, isOn })

/** How wide cards are at 100%, how high for that, and the space between them. */
const SHAPES = {
  poster: { width: 254, height: 1.5, gap: 43 },
  square: { width: 254, height: 1, gap: 43 },
  person: { width: 211, height: 1.5, gap: 43 },
  wide: { width: 504, height: 9 / 16, gap: 36 },
  still: { width: 504, height: 9 / 16, gap: 36 },
}
const WIDTH = 1740
/** How large a card is. In a grid as many of about that size as fill the width, where wide ones may leave some of it. */
export function cardSize(shape, percent = prefs.cardSize, isGrid) {
  const { height, gap, width: usual } = SHAPES[shape], isWide = usual > 500, wanted = Math.round(usual * percent / 100), columns = Math.max(1, Math.round((WIDTH + gap) / (wanted + gap)))
  const whole = Math.floor((WIDTH - gap * (columns - 1)) / columns), width = !isGrid ? wanted : isWide ? Math.min(wanted, whole) : whole
  return { width, height: Math.round(width * height), gap, columns }
}

/** `old` is the card this title had before. Its picture stays on the screen when it's the same one. */
function makeCard(line, i, old) {
  const item = line.items[i], { width, height } = line.size
  const el = h('div', `card ${line.shape}`)
  el.style.width = `${width}px`
  el.style.height = `${height + captionHeight(line)}px`
  if (!item) { const blank = h('div', 'picture'); blank.style.height = `${height}px`; return add(el, [blank]) }
  const view = line.draw(item), keeps = old && old.view && JSON.stringify([old.view.picture, old.view.title]) === JSON.stringify([view.picture, view.title])
  // It may have moved since.
  const isSeen = () => line.sees(line.items[i] === item ? i : line.items.findIndex((x) => x && x.Id === item.Id))
  const pic = keeps ? old.firstChild : picture(view.picture, width, view.title, isSeen)
  if (keeps) Array.from(pic.children).forEach((x) => { if (/^(progress|seen)$/.test(x.className)) x.remove() })
  el.view = view
  if (view.isDim) el.classList.add('dim')
  pic.style.height = `${height}px`
  if (view.progress > 0 && view.progress < 1) { const bar = h('i'); bar.style.width = `${view.progress * 100}%`; pic.appendChild(h('div', 'progress', bar)) }
  if (view.isPlayed && prefs.showsWatchedMarks) pic.appendChild(h('div', 'seen', icon('check')))
  if (!captionHeight(line)) return add(el, [pic])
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
  return old && old.size && line.sees(i) ? arrive(el) : el
}
/** How much room the words under a card take. Posters can do without: they have the name in the picture. */
const captionHeight = ({ shape, hasText, isNamed }) => (!hasText && !isNamed && shape === 'poster' && !prefs.showsNames ? 0 : 20 + Math.round((hasText ? 182 : 68) * prefs.textSize / 100))
/** The page on top is in sight, and so is the one that a menu is over. */
const isInSight = (page) => page === top() || (top() instanceof Menu && page === app.pages[app.pages.length - 2])
/** Whether a row of pictures is on the screen once its page has stopped moving. It starts `from` under the top of its line, or else it's the only one there and ends with it. */
function isOnScreen(line, from) {
  const { page, size: { height } } = line
  if (!page) return true
  if (!isInSight(page) || !page.el.parentNode) return false
  const place = page.placeOf(line), y = place.top - page.y + (from == null ? place.height - captionHeight(line) - height : from)
  return y < 1080 && y + height > 0
}

/** Draws the cards around the one with focus. While that one is there already the rest waits for the next frame, so that focus moves at once. */
function renderAround(line) {
  if (!line.cards.has(line.at)) return line.render()
  if (line.isWaiting) return
  line.isWaiting = true
  requestAnimationFrame(() => { line.isWaiting = false; if (line.el.parentNode) line.render() })
}

/** The frame around the card with focus. A line has one, which goes from card to card: nothing has to be drawn again for that, as it is when each card has its own. */
class Ring {
  constructor({ width, height }) {
    this.el = h('div', 'ring')
    this.el.style.width = `${width + 18}px`
    this.el.style.height = `${height + 18}px`
  }
  /** It glides, but doesn't come from where it was last when it had been gone. */
  show(x, y) {
    if (!this.isOn) this.el.classList.add('still')
    move(this.el, x - 9, y - 9)
    if (!this.isOn) { this.isOn = true; this.el.classList.add('on'); requestAnimationFrame(() => requestAnimationFrame(() => this.el.classList.remove('still'))) }
  }
  hide() { if (this.isOn) { this.isOn = false; this.el.classList.remove('on') } }
}

/** A row of cards under a heading. Only the ones near the screen exist, and none before the row itself is near when it `sleeps`. */
export class Row {
  /** `draw` turns an item into `{ picture, title, line, text, progress, isPlayed }`. */
  constructor({ title, head, items, shape, draw, open, hold, focused, hasText, isNamed, sleeps }) {
    Object.assign(this, { shape, draw, open, hold, focused, hasText, isNamed, isAsleep: !!sleeps, at: 0, shift: 0, cards: new Map() })
    this.size = this.measured
    this.ring = new Ring(this.size)
    this.holder = h('div', 'cards')
    this.track = h('div', 'track', this.holder, this.ring.el)
    this.track.style.height = `${this.size.height + captionHeight(this)}px`
    this.el = h('div', 'row', title ? h('h2', '', title) : null, head, this.track)
    this.set(items || [])
  }
  /** Episodes come with a synopsis, which wants the usual width. */
  get measured() { return cardSize(this.shape, this.hasText ? 100 : undefined) }
  resize() {
    this.size = this.measured
    this.cards.forEach(discard)
    this.cards.clear()
    this.ring.el.remove()
    this.ring = new Ring(this.size)
    this.track.appendChild(this.ring.el)
    this.track.style.height = `${this.size.height + captionHeight(this)}px`
    this.place(true)
    this.render()
    if (this.hasFocus) this.ring.show(this.at * this.step, 0)
  }
  get step() { return this.size.width + this.size.gap }
  set(items) {
    const id = this.items && this.items[this.at] && this.items[this.at].Id
    if (this.items && (items === this.items || JSON.stringify(items) === JSON.stringify(this.items))) return
    const old = this.items && keepCards(this)
    this.items = items
    const again = items.findIndex((x) => x.Id === id)
    this.at = again >= 0 ? again : Math.min(this.at, Math.max(0, items.length - 1))
    this.place()
    this.render(old)
    if (old) old.forEach(discard)
    if (this.hasFocus && items.length) this.focus()
  }
  /** Goes back to its start, for something else to be shown in it. */
  rewind() { if (this.at || this.shift) { this.at = 0; this.shift = 0; this.wasHere = false; this.place(true); this.render() } }
  wake() { if (this.isAsleep) { this.isAsleep = false; this.render() } }
  askForPictures() { askForPictures(this) }
  /** Draws nothing more, and stops waiting for pictures. */
  release() { this.isOver = true; this.cards.forEach(giveUp) }
  get isReady() { return this.items.length > 0 }
  sees(i) { const x = i * this.step - this.shift; return x > -this.step && x < 1920 && isOnScreen(this) }
  /** Puts an item at the start of what's seen. */
  startAt(i) { if (i > 0) { this.at = i; this.shift = this.step * i; this.place(true); this.render() } }
  render(old) {
    if (this.isAsleep || this.isOver) return
    const from = Math.floor(this.shift / this.step) - 2, to = from + Math.ceil(1920 / this.step) + 5
    this.cards.forEach((el, i) => { if (i < from || i > to) { discard(el); this.cards.delete(i) } })
    for (let i = Math.max(0, from); i <= Math.min(to, this.items.length - 1); i++) {
      if (this.cards.has(i)) continue
      const el = cardAt(this, i, old)
      el.style.left = `${i * this.step}px`
      this.cards.set(i, el)
      if (el.parentNode !== this.holder) this.holder.appendChild(el)
    }
  }
  place(isAtOnce) {
    const start = this.at * this.step, before = this.placed
    if (start < this.shift) this.shift = start
    if (start + this.size.width > this.shift + WIDTH) this.shift = start + this.size.width - WIDTH
    if (before === this.shift || (before == null && !this.shift)) return
    this.placed = this.shift
    this.track.classList.toggle('still', !!isAtOnce)
    move(this.track, -this.shift, 0)
  }
  focus(x) {
    if (x != null && !this.hasFocus && !this.wasHere) {
      const i = Math.round((x - 90 + this.shift - this.size.width / 2) / this.step)
      this.at = Math.max(0, Math.min(this.items.length - 1, i))
    }
    this.wasHere = true
    this.wake()
    this.hasFocus = true
    this.place()
    renderAround(this)
    this.ring.show(this.at * this.step, 0)
    if (this.focused) this.focused(this.items[this.at], this.items[this.at + 1])
  }
  blur() { this.hasFocus = false; this.ring.hide() }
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
  constructor({ shape, draw, open, hold, focused, need }) {
    Object.assign(this, { shape, draw, open, hold, focused, need, at: 0, cards: new Map(), items: [], count: 0, holders: new Map() })
    this.size = cardSize(shape, undefined, true)
    this.ring = new Ring(this.size)
    this.el = h('div', 'grid', this.ring.el)
  }
  release() { this.isOver = true; clearTimeout(this.timer); this.timer = 0; this.cards.forEach(giveUp) }
  get isReady() { return this.count > 0 }
  sees(i) { return isOnScreen(this, Math.floor(i / this.columns) * this.pitch) }
  resize() {
    this.size = cardSize(this.shape, undefined, true)
    this.cards.forEach(discard)
    this.cards.clear()
    this.holders.clear()
    this.ring = new Ring(this.size)
    put(this.el, this.ring.el)
    this.set(this.items, this.count)
  }
  get columns() { return this.size.columns }
  get pitch() { return this.size.height + captionHeight(this) + (captionHeight(this) ? 51 : this.size.gap) }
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
  /** Goes back to the start, for a page that's shown again later. */
  reset() {
    this.isOver = false
    this.at = 0
    // Those that were given up on would stay as blurs, and those that didn't come as names.
    this.cards.forEach((el, i) => { if ((el.firstChild.isGone && !el.firstChild.isHere) || el.firstChild.isLost) { discard(el); this.cards.delete(i) } })
    this.render()
  }
  askForPictures() { askForPictures(this) }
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
  }
  /** Each row has a holder with a layer of its own, so that the TV draws only that when it comes. */
  holder(row) {
    let el = this.holders.get(row)
    if (!el) {
      el = h('div', 'cards')
      el.style.top = `${row * this.pitch}px`
      el.style.height = `${this.size.height + captionHeight(this)}px`
      this.holders.set(row, el)
      this.el.insertBefore(el, this.ring.el)
    }
    return el
  }
  render(old) {
    if (this.isOver) return
    const row = Math.floor(this.at / this.columns), last = Math.ceil(this.count / this.columns) - 1
    // At first only what's on the screen. What's under it comes a row at a time, once that's there.
    this.drawn = Math.max(this.drawn || 0, row + 1)
    const from = Math.max(0, row - 2), to = Math.min(last, row + 3, this.drawn)
    this.cards.forEach((el, i) => { const n = Math.floor(i / this.columns); if (n < from || n > to) { discard(el); this.cards.delete(i) } })
    for (let i = from * this.columns; i < Math.min(this.count, (to + 1) * this.columns); i++) {
      if (this.cards.has(i)) continue
      if (!this.items[i] && this.need) this.need(i)
      const el = cardAt(this, i, old), holder = this.holder(Math.floor(i / this.columns))
      el.style.left = `${(i % this.columns) * (this.size.width + this.size.gap)}px`
      this.cards.set(i, el)
      if (el.parentNode !== holder) holder.appendChild(el)
    }
    this.holders.forEach((el, n) => { if (n < from || n > to) { el.remove(); this.holders.delete(n) } })
    // What's ten rows away is asked for already, so that it's here when a held button gets there.
    if (this.need) for (const i of [Math.max(0, this.at - 10 * this.columns), Math.min(this.count - 1, this.at + 10 * this.columns)]) if (this.count && !this.items[i]) this.need(i)
    if (to < Math.min(last, row + 3) && !this.timer) this.timer = setTimeout(() => { this.timer = 0; this.drawn++; this.render() }, 100)
  }
  /** Where the focused row starts and ends, for the page to scroll to. */
  get part() { const top = Math.floor(this.at / this.columns) * this.pitch; return { top, bottom: top + this.pitch - 30, isFirst: this.at < this.columns } }
  focus(x) {
    if (x != null && !this.hasFocus && this.at < this.columns) {
      this.at = Math.max(0, Math.min(this.count - 1, this.columns - 1, Math.round((x - 90 - this.size.width / 2) / (this.size.width + this.size.gap))))
    }
    this.hasFocus = true
    renderAround(this)
    this.ring.show((this.at % this.columns) * (this.size.width + this.size.gap), Math.floor(this.at / this.columns) * this.pitch)
    const item = this.items[this.at]
    if (item && this.focused) this.focused(item, this.items[this.at + 1])
  }
  blur() { this.hasFocus = false; this.ring.hide() }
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
    /** Where the lines are, until something about the page changes. */
    this.places = new Map()
  }
  add(line, before) {
    line.page = this
    this.places.clear()
    const at = before ? this.lines.indexOf(before) : -1
    if (at >= 0) { this.lines.splice(at, 0, line); this.scroll.insertBefore(line.el, before.el); if (this.at >= at) this.at++ } else { this.lines.push(line); this.scroll.appendChild(line.el) }
    return line
  }
  drop(line) {
    const at = this.lines.indexOf(line)
    if (at < 0) return
    this.places.clear()
    this.lines.splice(at, 1)
    // It goes first: giving up on its pictures lets others load, which looks at where the other lines are.
    line.el.remove()
    if (line.release) line.release()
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
    this.wakeNear()
    return true
  }
  /** Draws the rows next to the one with focus now, and the others one at a time while nothing much happens. */
  wakeNear() {
    this.lines.forEach((line, i) => { if (line.isAsleep && Math.abs(i - this.at) < 2) line.wake() })
    clearTimeout(this.waking)
    const next = () => this.lines.filter((x) => x.isAsleep).sort((a, b) => Math.abs(this.lines.indexOf(a) - this.at) - Math.abs(this.lines.indexOf(b) - this.at))[0]
    const wake = () => { const line = next(); if (!line) return; line.wake(); this.waking = setTimeout(wake, 150) }
    if (next()) this.waking = setTimeout(wake, 450)
  }
  /** Focus goes to `preferred`, or else the first line that has something. */
  focusFirst() {
    const line = this.preferred && this.preferred.isReady ? this.preferred : this.lines.find((l) => l.isReady && !l.isBar) || this.lines.find((l) => l.isReady)
    return !!line && this.focus(line)
  }
  /** The server is back, so the pictures that didn't come get another try. */
  askForPictures() { for (const line of this.lines) if (line.askForPictures) line.askForPictures() }
  /** Nothing more is drawn or fetched for it. */
  rest() { clearTimeout(this.waking); for (const line of this.lines) if (line.release) line.release() }
  /** Where a line is. Asking makes the TV lay out the page, so it's asked once. Behind other pages or a video it's nowhere, and has no height. */
  placeOf(line) {
    const known = this.places.get(line)
    if (known) return known
    const place = { top: line.el.offsetTop, height: line.el.offsetHeight }
    if (place.height) this.places.set(line, place)
    return place
  }
  /** Brings the line with focus into view. With `isAtOnce` it doesn't glide. That's for after lines have come or gone above it, also while the page was hidden. */
  reveal(isAtOnce) {
    const line = this.line
    if (!line || !this.el.parentNode || this.isPointed) return
    const place = this.placeOf(line)
    if (!place.height) return
    let top = place.top, bottom = top + place.height
    if (line.part) { const part = line.part; bottom = top + part.bottom; if (!part.isFirst) top += part.top }
    const stop = this.stops.filter((s) => s <= top && bottom - s <= 1080).pop()
    this.scrollTo(stop == null ? Math.max(0, top - (line.part ? 60 : 96)) : stop, isAtOnce)
  }
  scrollTo(y, isAtOnce) {
    if (y === this.y) return
    const isFar = Math.abs(y - this.y) > 700
    this.y = y
    move(this.scroll, 0, -y, isFar)
    if (isAtOnce) this.scroll.style.transitionDuration = '0s'
    if (this.scrolled) this.scrolled(y)
  }
  key(key) {
    const line = this.line
    if (!line) return false
    if (line.key(key)) { if (key === 'ok') this.places.clear(); this.reveal(); return true }
    if (key !== 'up' && key !== 'down') return false
    const x = line.x
    for (let i = this.at + (key === 'up' ? -1 : 1); i >= 0 && i < this.lines.length; i += key === 'up' ? -1 : 1) if (this.lines[i].isReady) { this.focus(this.lines[i], x); return true }
    return true
  }
  /** Another size of posters or words can arrive from the server while the page is already open. */
  resize() {
    this.places.clear()
    for (const line of this.lines) if (line.resize) line.resize()
    this.reveal(true)
  }
  // What a page can add: shown(), hidden(), back(), closed()
}

/** What can be done to a title, one under the other over the page it's on. */
export class Menu extends Page {
  /** `list` has a name and what it does for each. */
  constructor(title, line, list, close) {
    super('menu')
    this.scroll.appendChild(h('h1', '', title))
    this.scroll.appendChild(h('p', 'quiet', line || ' '))
    // The page is back before anything on it changes.
    for (const [name, run] of list.filter(Boolean)) this.add(new Buttons([button(name, () => { close(); run() })]))
  }
  reveal(immediate) {
    // Chapter, queue and track lists can be taller than the screen.
    if (this.lines.length > 8 || this.scroll.scrollHeight > 1080) {
      this.el.classList.add('long')
      super.reveal(immediate)
    }
  }
}

/** A few words in the middle of the screen, with what can be done about it. */
export class Message extends Page {
  constructor(text, list) {
    super('message')
    this.scroll.appendChild(h('h1', '', text))
    this.add(new Buttons(list, 'big'))
  }
}
