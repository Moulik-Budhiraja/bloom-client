// Photo albums and books both turn with the remote. OK brings up the actions for what's on screen.
import { app, changed, close, open, top } from './app.js'
import { arrive } from './motion.js'
import { accountKey, read, write } from './store.js'
import { h, Menu, Page, put } from './ui.js'
import { openBook } from './viewerBooks.js'
import { downloadAction } from './offline.js'

const clamp = (x, min, max) => Math.max(min, Math.min(x, max))
const isPhoto = (item) => item && item.Type === 'Photo'

export function view(item, { offline } = {}) {
  const page = top(), line = page && page.line
  const photos = isPhoto(item) && line && line.items ? line.items.filter(isPhoto) : []
  const album = line && line === page.grid && line.count > photos.length && page.query && page.query.sortBy !== 'Random' ? page.query : null
  return open(new Viewer(item, photos, album, offline))
}

function details(item) {
  const exposure = item.ExposureTime
  return [item.PremiereDate && item.PremiereDate.slice(0, 10), item.CameraModel, item.Aperture && 'f/' + item.Aperture,
    exposure && (exposure < 1 ? '1/' + Math.round(1 / exposure) : exposure) + ' s', item.IsoSpeedRating && 'ISO ' + item.IsoSpeedRating].filter(Boolean).join(' · ')
}

class Viewer extends Page {
  constructor(item, photos, album, offline) {
    super('viewer')
    this.client = app.client
    this.album = album
    this.photos = isPhoto(item) ? photos.some((p) => p.Id === item.Id) ? photos : [item] : null
    this.item = item
    this.offline = offline
    this.index = this.photos ? this.photos.findIndex((p) => p.Id === item.Id) : 0
    this.bookmark = 'book ' + accountKey(app.account) + '/' + item.Id
    this.saved = read(this.bookmark)
    this.name = h('h2')
    this.info = h('span', 'quiet')
    this.counter = h('span')
    this.header = h('div', '', this.name, this.info, this.counter)
    this.stage = h('div')
    this.spinner = h('div', 'wait')
    this.spinner.style.position = 'absolute'
    this.notice = h('h2')
    put(this.el, this.stage, this.header, this.spinner, this.notice)
    Object.assign(this.stage.style, { position: 'absolute', width: '100%', height: '100%', display: 'flex', justifyContent: 'center', alignItems: 'center' })
    Object.assign(this.header.style, { position: 'absolute', width: '100%', display: 'flex', alignItems: 'center', padding: '44px 90px 70px', background: 'linear-gradient(rgba(13,14,15,.85), transparent)', transition: 'opacity .24s', pointerEvents: 'none' })
    Object.assign(this.notice.style, { position: 'absolute', left: '90px', right: '90px', top: '48%', textAlign: 'center' })
    for (const el of [this.info, this.name]) Object.assign(el.style, { whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis', marginRight: '30px' })
    Object.assign(this.counter.style, { marginLeft: 'auto', flexShrink: '0' })
    // LG's pointer can also turn the page without a directional key.
    this.el.addEventListener('click', (event) => {
      if (top() !== this || app.player) return
      const x = event.clientX
      this.key(this.zoom || this.failed ? 'ok' : x < 480 ? 'left' : x > 1440 ? 'right' : 'ok')
    })
    this.el.addEventListener('mousemove', () => this.wake())
  }

  get count() { return this.photos ? this.photos.length : this.book ? this.book.count : 0 }
  get here() { return !this.done && this.client === app.client }
  shown(first) {
    if (first) {
      if (!this.photos) return this.fetchBook()
      this.display()
      if (this.album) this.fillAlbum()
    } else { this.wake(); this.schedule() }
  }
  hidden() { clearTimeout(this.timer); clearTimeout(this.fade) }
  closed() {
    this.done = true
    this.clear()
    if (this.book) this.book.close()
    if (this.reader) this.reader.cancel().catch(() => {})
    if (this.ahead) this.ahead.removeAttribute('src')
    this.book = this.photos = this.offline = null
  }
  clear() {
    this.turn = {}
    this.zoom = this.x = this.y = 0
    this.failed = false
    if (this.loading) { this.loading.onload = this.loading.onerror = null; this.loading.removeAttribute('src'); this.loading = null }
    if (this.picture && this.picture.release) this.picture.release()
    if (this.url) URL.revokeObjectURL(this.url)
    this.url = this.picture = null
    if (this.done || !this.photos) put(this.stage)
    clearTimeout(this.timer)
  }

  /** A large album can have gaps where the grid hasn't loaded yet. Keep its order and filters. */
  async fillAlbum() {
    const photos = []
    try {
      while (this.here) {
        const { Items, TotalRecordCount } = await this.client.items(Object.assign({}, this.album, { includeItemTypes: 'Photo', startIndex: photos.length, limit: 500, enableTotalRecordCount: true }))
        if (!Items.length || !Items.every(isPhoto)) return
        photos.push(...Items)
        if (!(photos.length < TotalRecordCount)) break
      }
      const index = photos.findIndex((p) => p.Id === this.item.Id)
      if (this.here && index >= 0 && photos.length > this.count) {
        photos[index] = this.item
        this.photos = photos
        this.index = index
        this.wake()
      }
    } catch (e) { /* The pictures from the row are still there. */ }
  }

  async fetchBook() {
    this.failed = false
    this.notice.textContent = ''
    this.spinner.classList.add('on')
    this.wake()
    try {
      const response = this.offline ? new Response(this.offline) : await this.client.answer('/Items/' + this.item.Id + '/Download', null, 120000)
      let bytes
      if (response.body) {
        const reader = this.reader = response.body.getReader(), parts = []
        while (this.here) {
          const part = await reader.read()
          if (part.done) break
          parts.push(part.value)
        }
        this.reader = null
        if (!this.here) { reader.cancel().catch(() => {}); return }
        bytes = new Uint8Array(parts.reduce((n, part) => n + part.length, 0))
        let at = 0
        for (const part of parts) { bytes.set(part, at); at += part.length }
      } else bytes = new Uint8Array(await response.arrayBuffer())
      if (!this.here) return
      const book = await openBook(bytes)
      if (!this.here) return book.close()
      if (!book.count) { book.close(); throw new Error() }
      this.book = book
      const share = (this.item.UserData || {}).PlayedPercentage || 0
      this.index = clamp(this.saved ? this.saved.index : Math.floor(share / 100 * book.count), 0, book.count - 1)
      this.display()
    } catch (e) { if (this.here) this.fail(e && e.status === 403 ? 'Your account can’t download books.' : 'This book couldn’t be opened.') }
  }

  wake() {
    clearTimeout(this.fade)
    this.name.textContent = this.item.Name
    this.info.textContent = this.photos ? details(this.metadata || this.item) : ''
    const count = this.count > 1 ? (this.index + 1) + ' of ' + this.count : ''
    this.counter.textContent = [this.playing && 'Slideshow', count].filter(Boolean).join(' · ')
    this.header.style.opacity = '1'
    if (this.photos) this.fade = setTimeout(() => { this.header.style.opacity = '0' }, 2500)
  }
  fail(message) {
    this.failed = true
    put(this.stage)
    this.spinner.classList.remove('on')
    this.notice.textContent = message + ' Press OK to try again.'
    this.schedule()
  }
  async display(moved = false) {
    this.clear()
    const turn = this.turn, current = () => this.here && this.turn === turn
    if (this.photos) { this.item = this.photos[this.index]; this.metadata = null }
    this.wake()
    this.notice.textContent = ''
    this.spinner.classList.add('on')
    const ready = (el) => {
      if (!current()) { if (el.release) el.release(); return }
      this.loading = null
      this.picture = el
      this.spinner.classList.remove('on')
      if (this.book && this.book.chapters) {
        Object.assign(el.style, { width: '1220px', height: '900px', marginTop: '70px', overflow: 'hidden', overflowWrap: 'break-word', font: '500 3.6rem/1.55 Gelasio,serif' })
      } else {
        el.style.maxWidth = '100%'
        if (this.photos) el.style.maxHeight = '100%'
        else Object.assign(el.style, { marginTop: '108px', maxHeight: '972px' })
      }
      put(this.stage, arrive(el))
      if (this.book) {
        if (!moved && this.saved) el.scrollTop = this.saved.offset
        if (moved) this.save()
        if (!this.offline && moved && this.count > 1 && this.index === this.count - 1 && !(this.item.UserData || {}).Played) this.mark('Played', true)
      } else {
        this.schedule()
        // On a slow connection the TV can fetch the next picture while this one is showing.
        if (this.count > 1) {
          const next = this.photos[(this.index + 1) % this.count]
          if (!this.ahead) this.ahead = h('img')
          this.ahead.src = this.client.image(next.Id, 'Primary', (next.ImageTags || {}).Primary, 1920)
        }
      }
    }
    const error = () => { if (current()) this.fail(this.photos ? 'This photo couldn’t be shown.' : 'This page couldn’t be shown.') }
    try {
      let url
      if (this.photos) {
        const item = this.item
        url = this.client.image(item.Id, 'Primary', (item.ImageTags || {}).Primary, 1920)
        this.client.item(item.Id).then((full) => {
          if (!current() || !full) return
          this.metadata = full
          this.info.textContent = details(full)
          if (full.UserData && !item.UserData) item.UserData = full.UserData
        }, () => {})
      } else {
        const page = await this.book.page(this.index)
        if (!(page instanceof Blob)) return ready(page)
        if (!current()) return
        url = this.url = URL.createObjectURL(page)
      }
      const image = this.loading = h('img')
      image.onload = () => ready(image)
      image.onerror = error
      image.src = url
    } catch (e) { error() }
  }

  save() {
    this.saved = { index: this.index, offset: this.picture.scrollTop || 0 }
    write(this.bookmark, this.saved)
  }
  async mark(key, on, item = this.item) {
    try {
      await this.client[key === 'Played' ? 'setPlayed' : 'setFavorite'](item.Id, on)
      if (this.client !== app.client) return
      item.UserData = Object.assign({}, item.UserData, { [key]: on })
      changed()
    } catch (e) { if (this.here && top() === this) open(new Menu('Couldn’t save this change', item.Name, [['Try again', () => this.mark(key, on, item)], ['Cancel', () => {}]], close)) }
  }
  schedule() {
    clearTimeout(this.timer)
    if (this.playing && top() === this && (this.picture || this.failed)) this.timer = setTimeout(() => {
      if (!this.here || top() !== this || document.hidden || app.player) return
      this.index = (this.index + 1) % this.count
      this.display(true)
    }, 5000)
  }
  plays(key) {
    if (!this.photos || this.count < 2) return
    this.playing = key === 'play' || (key === 'playpause' && !this.playing)
    this.resetZoom()
    this.wake()
    this.schedule()
  }
  resetZoom() { this.zoom = this.x = this.y = 0; if (this.picture) this.picture.style.transform = '' }
  back() { if (!this.zoom) return false; this.resetZoom(); return true }
  key(key) {
    if (this.zoom) {
      if (key === 'ok') return this.resetZoom()
      const dx = Math.max(0, (this.picture.offsetWidth * this.zoom - 1920) / 2), dy = Math.max(0, (this.picture.offsetHeight * this.zoom - 1080) / 2 + (this.photos ? 0 : 54))
      this.x = clamp(this.x + (key === 'left' ? 200 : key === 'right' ? -200 : 0), -dx, dx)
      this.y = clamp(this.y + (key === 'up' ? 160 : key === 'down' ? -160 : 0), -dy, dy)
      this.picture.style.transform = 'translate(' + this.x + 'px,' + this.y + 'px) scale(' + this.zoom + ')'
      return
    }
    if (key === 'left' || key === 'right') {
      const next = this.index + (key === 'left' ? -1 : 1)
      if (next >= 0 && next < this.count) { this.index = next; this.display(true) }
      return
    }
    if (this.book && this.book.chapters && this.picture && (key === 'up' || key === 'down')) {
      this.picture.scrollTop += key === 'up' ? -680 : 680
      return this.save()
    }
    if (key !== 'ok') return this.wake()
    if (this.failed) return this.count ? this.display(!this.saved || this.index !== this.saved.index) : this.fetchBook()
    if (!this.picture) return
    const data = this.item.UserData || {}
    const zoom = (scale) => { this.plays('pause'); this.zoom = scale; this.key('zoom') }
    const actions = [
      this.photos && this.count > 1 && [this.playing ? 'Stop slideshow' : 'Slideshow', () => this.plays('playpause')],
      !(this.book && this.book.chapters) && ['Zoom 2×', () => zoom(2)],
      !(this.book && this.book.chapters) && ['Zoom 3×', () => zoom(3)],
      !this.offline && [data.IsFavorite ? 'Remove from favorites' : 'Add to favorites', () => this.mark('IsFavorite', !data.IsFavorite)],
      this.book && !this.offline && [data.Played ? 'Mark as unread' : 'Mark as read', () => this.mark('Played', !data.Played)],
      this.book && !this.offline && downloadAction(this.item),
      this.book && this.index > 0 && ['Start over', () => { this.index = 0; this.display(true) }],
    ].filter(Boolean)
    if (!actions.length) return this.wake()
    const menu = new Menu(this.item.Name, this.info.textContent, actions, close)
    Object.assign(menu.scroll.firstChild.style, { whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' })
    open(menu)
  }
}
