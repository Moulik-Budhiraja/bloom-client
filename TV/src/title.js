// A film's or show's own page: its art behind everything, and the details further down over the same art out of focus.
import { app, changed, load, top } from './app.js'
import * as art from './art.js'
import { trim } from './api.js'
import { soft } from './blur.js'
import { arrive, decoded, depart } from './motion.js'
import { isLocal, prefs } from './preferences.js'
import { playTheme, stopTheme } from './theme.js'
import * as text from './text.js'
import { Buttons, h, icon, Page, put, Row } from './ui.js'
import { cardFor, pointedAt, posterWidth, shapeOf, show, wideWidth } from './pages.js'
import { drop, play, ready } from './player.js'

/** The server goes by the account's setting for those that are missing, and this TV may have its own. */
const episodesOf = (id, season) => (prefs.DisplayMissingEpisodes && isLocal('DisplayMissingEpisodes') ? app.client.episodesWithMissing(id, season) : app.client.episodes(id, season, prefs.DisplayMissingEpisodes))

/** Everything a title's page shows. `early` gets what the first screen needs before the rest is here. */
export async function titleData(item, early = () => {}) {
  const { client } = app, quiet = (p, none) => p.catch(() => none), isShow = item.Type === 'Series'
  const others = Promise.all([quiet(client.similar(item.Id), []), quiet(client.extras(item.Id), [])])
  const [all, seasons, half, next] = await Promise.all([
    client.item(item.Id),
    isShow ? quiet(client.seasons(item.Id, prefs.DisplayMissingEpisodes), []) : [],
    isShow ? quiet(client.items({ parentId: item.Id, recursive: true, includeItemTypes: 'Episode', isMissing: false, limit: 1, filters: 'IsResumable', sortBy: 'DatePlayed', sortOrder: 'Descending' }).then((x) => x.Items), []) : [],
    isShow ? quiet(client.nextUp(item.Id), []) : [],
  ])
  let upNext = half[0] || next[0] || null
  if (isShow && !upNext) {
    const list = await quiet(client.items({ parentId: item.Id, recursive: true, includeItemTypes: 'Episode', isMissing: false, limit: 40, sortBy: 'ParentIndexNumber,IndexNumber' }).then((x) => x.Items), [])
    upNext = list.find((x) => x.ParentIndexNumber !== 0) || list[0] || null
  }
  const season = seasons.find((x) => upNext && x.Id === upNext.SeasonId) || seasons.find((x) => x.IndexNumber !== 0) || seasons[0]
  const show = trim(all)
  // Without its episodes there's enough for the first screen.
  if (season) early({ item: show, seasons, upNext, season: season.Id, episodes: null, similar: [], extras: [] })
  const episodes = season ? await quiet(episodesOf(item.Id, season.Id), []) : []
  const data = { item: show, seasons, upNext, season: season ? season.Id : null, episodes, similar: [], extras: [] }
  early(data)
  const [similar, extras] = await others
  return Object.assign({}, data, { similar, extras })
}

/** Asks the server how something would be played, so that Play has one thing less to wait for. */
export function getReady(item) { ready(item, false) }

/** Each person once, with everything they did. Directors come last, after the cast and the rest of the crew. */
export function credits(people) {
  const list = [], byId = {}
  for (const person of people.filter((x) => x.Type !== 'Director').concat(people.filter((x) => x.Type === 'Director'))) {
    if (!person.Name) continue
    const role = person.Role || (person.Type === 'Actor' ? '' : person.Type === 'GuestStar' ? 'Guest' : person.Type || ''), key = person.Id || person.Name
    if (byId[key]) { if (role && !byId[key].roles.includes(role)) byId[key].roles.push(role) } else list.push(byId[key] = { Id: person.Id, Name: person.Name, Type: 'Person', PrimaryImageTag: person.PrimaryImageTag, ImageBlurHashes: person.ImageBlurHashes, roles: role ? [role] : [] })
  }
  return list
}

/** Draws a picture small and out of focus, for one that came without a blur of its own. */
function blurred(image) {
  // The canvas has a blur of its own, which holds the TV up for a tenth of a second. Many faint copies of a tiny picture look the same.
  const w = 96, height = 54, paper = () => { const canvas = h('canvas'); canvas.width = w; canvas.height = height; return canvas }
  const scale = Math.max(w / image.naturalWidth, height / image.naturalHeight) * 1.12, iw = image.naturalWidth * scale, ih = image.naturalHeight * scale
  let from = paper()
  from.getContext('2d').drawImage(image, (w - iw) / 2, (height - ih) / 2, iw, ih)
  for (const [x, y] of [[1, 0], [0, 1], [1, 0], [0, 1]]) {
    const to = paper(), pen = to.getContext('2d')
    pen.drawImage(from, 0, 0)
    // Each one gets the same share in the end.
    const steps = [-1, 1, -2, 2, -3, 3]
    steps.forEach((n, i) => { pen.globalAlpha = 1 / (i + 2); pen.drawImage(from, n * x, n * y) })
    from = to
  }
  return from
}
/** A blur under a shade, and only from a height down when there's a `from`. The TV stretches it over the screen, so it never has to blur anything while it moves. */
function shaded(blur, from, shade) {
  const canvas = h('canvas'), w = canvas.width = 480, height = canvas.height = 270, pen = canvas.getContext('2d')
  pen.imageSmoothingQuality = 'high'
  pen.drawImage(blur, 0, 0, w, height)
  if (shade) { pen.fillStyle = `rgba(13,14,15,${shade})`; pen.fillRect(0, 0, w, height) }
  if (from) {
    const mask = pen.createLinearGradient(0, 0, 0, height)
    for (let i = 0; i <= 10; i++) { const t = i / 10; mask.addColorStop(from + (1 - from) * t, `rgba(0,0,0,${t})`) }
    pen.globalCompositeOperation = 'destination-in'
    pen.fillStyle = mask
    pen.fillRect(0, 0, w, height)
  }
  return canvas
}

/** What lies behind a title's page: its art, which comes out of a blur when it's here. It stays still while the page scrolls over it, and goes back into the blur as the details come up. */
export class Behind {
  constructor(item, isCovered) {
    this.el = h('div', 'behind')
    this.isCovered = isCovered
    this.level = isCovered ? 1 : 0
    this.madeAt = Date.now()
    this.set(item)
  }
  set(item) {
    const wanted = art.backdrop(item, 1920), key = JSON.stringify(wanted)
    if (!wanted || key === this.key) return
    this.key = key
    this.sharp = null
    const blur = soft(art.hashOf(wanted), 32), isMine = () => key === this.key
    if (blur) this.put(blur)
    else {
      Promise.resolve(art.find(art.backdrop(item, 300), 300)).then((url) => {
        if (!url || !isMine()) return
        const image = new Image()
        image.onload = () => { if (isMine()) this.put(blurred(image)) }
        image.src = url
      })
    }
    if (!this.isCovered) Promise.resolve(art.find(wanted, 1920)).then((url) => { if (url && isMine()) this.whole(url, art.backdrop(item)) })
  }
  /** The blur, and over the art its lower part under a shade for the words. */
  put(blur) {
    const old = Array.from(this.el.children).filter((x) => x !== this.sharp), come = old.length || Date.now() - this.madeAt > 50 ? arrive : (el) => el
    this.blur = blur
    this.all = null
    if (!this.isCovered) {
      if (!this.sharp || !this.sharp.parentNode) this.el.appendChild(come(this.base = shaded(blur)))
      this.el.appendChild(come(shaded(blur, 0.3, 0.36)))
    }
    old.forEach((x) => depart(x))
    this.amount(this.level)
  }
  whole(url, original) {
    const show = (from) => {
      const image = new Image()
      image.onload = () => {
        if (this.sharp) return
        this.sharp = image
        // It's a lot for the TV to take in, so it waits until the page itself is there.
        setTimeout(() => decoded(image, () => {
          if (this.sharp !== image) return
          const { base } = this
          this.el.insertBefore(image, base && base.parentNode === this.el ? base.nextSibling : this.el.firstChild)
          arrive(image, 420)
          if (base) setTimeout(() => base.remove(), 440)
        }), Math.max(0, this.madeAt + 200 - Date.now()))
      }
      image.src = from
    }
    show(url)
    // The first time the server has to make this size, which can take it a while. The original is right there.
    if (original && original !== url) setTimeout(() => { if (!this.sharp && this.el.isConnected) show(original) }, 2500)
  }
  /** The whole blur, which nobody sees yet when the page opens. */
  finish() {
    if (this.all || !this.blur) return
    this.all = shaded(this.blur, 0, 0.5)
    this.all.className = 'all'
    this.el.appendChild(this.all)
  }
  /** How much of the whole blur is over the art, from 0 to 1. */
  amount(level) {
    this.level = level
    if (level) this.finish()
    if (this.all) this.all.style.opacity = level
  }
}

/** The server knows of it, but has no file. */
const isMissing = (item) => item.LocationType === 'Virtual'

class About {
  constructor(tagline, overview) {
    this.words = h('p', '', overview)
    this.el = h('div', 'about', tagline ? h('b', '', tagline) : null, this.words)
  }
  /** It only takes focus when some of it is cut off. */
  get isReady() { return this.isOpen || this.words.scrollHeight > this.words.clientHeight + 10 }
  focus() { this.el.classList.add('f') }
  blur() { this.el.classList.remove('f') }
  get x() { return 200 }
  key(key) { if (key === 'ok') { this.isOpen = !this.isOpen; this.el.classList.toggle('open', this.isOpen) } return key === 'ok' || key === 'left' || key === 'right' }
}

export class TitlePage extends Page {
  /** `place` can name a season and an episode to open at. */
  constructor(item, place = {}) {
    super('title')
    this.item = item
    this.place = place
    this.behind = new Behind(item)
    this.el.insertBefore(this.behind.el, this.scroll)
    this.name = h('div')
    this.facts = h('div', 'facts')
    this.actions = new Buttons([], 'big')
    this.front = h('div', 'front', this.name, this.facts, this.actions.el)
    this.scroll.appendChild(this.front)
    this.lines.push(this.actions)
    this.stops = [0, 1080]
    this.drawFront()
  }
  shown(isNew) {
    if (isNew) this.openedAt = Date.now()
    load(`title ${this.item.Id}`, (early) => titleData(this.item, early), (data) => { if (app.pages.includes(this)) this.show(data) }).catch((e) => { if (!this.data) put(this.facts, h('span', '', e.message)) })
    this.getTargetReady()
    this.hum()
  }
  hidden() { drop(); stopTheme() }
  /** The TV has one player, and what it opens ahead would cut off the music. */
  getTargetReady() { if (this.target) ready(this.target, !prefs.showBackdropMusic) }
  hum() { playTheme(this.item.Id, () => app.client.theme(this.item.Id)) }
  preferencesChanged(keys) {
    if (keys.includes('showsLogos')) this.drawFront()
    if (top() !== this) return
    if (keys.includes('DisplayMissingEpisodes')) { this.filled = null; this.shown() } else if (keys.includes('showBackdropMusic')) this.hum()
  }
  closed() { clearTimeout(this.later) }
  key(key) { if (key === 'down') this.showRest(); return super.key(key) }
  reveal() { if (this.line === this.actions) this.scrollTo(0); else super.reveal() }
  scrolled(y) { const way = Math.min(1, y / 650); this.behind.amount(way * way * (3 - 2 * way)) }
  /** Back from the details goes to the top first. */
  back() { return this.y > 0 && this.focus(this.actions) }

  // The first screen

  drawFront() {
    const { item } = this, logo = prefs.showsLogos ? art.logo(item, 760) : null, wanted = JSON.stringify([logo, item.Name])
    if (this.logoKey !== wanted || !this.hasName) {
      this.logoKey = wanted
      this.hasName = true
      const words = () => put(this.name, arrive(h('h1', item.Name.length > 26 ? 'long' : '', item.Name)))
      const url = art.find(logo, 500)
      const show = (found) => {
        if (this.logoKey !== wanted) return
        if (!found) return words()
        const image = h('img', 'logo')
        // A logo without a size of its own, as some drawings have, fills the space there is.
        image.onload = () => { const w = image.naturalWidth || 760, ht = image.naturalHeight || 290, fit = Math.min(760 / w, 290 / ht, w < 500 ? 1.6 : 3); image.style.width = `${Math.round(w * fit)}px`; image.style.height = `${Math.round(ht * fit)}px`; decoded(image, () => { if (this.logoKey === wanted) put(this.name, arrive(image)) }) }
        image.onerror = words
        image.src = found
      }
      if (url && url.then) url.then(show); else show(url)
    }
    const isShow = item.Type === 'Series', seasons = this.data ? this.data.seasons.length : 0
    const facts = [text.year(item), isShow && seasons > 1 ? `${seasons} seasons` : '', !isShow && text.seconds(item) ? text.runtime(text.seconds(item)) : '', item.OfficialRating].filter(Boolean).map(String), before = this.known || []
    // Only what's new comes in.
    if (facts.join() !== before.join()) put(this.facts, facts.map((x) => { const el = h('span', '', x); return before.includes(x) ? el : arrive(el) }))
    this.known = facts
    this.drawActions()
  }
  get target() { return this.item.Type === 'Series' ? this.data && this.data.upNext : this.item }
  drawActions() {
    const { item, target } = this, isShow = item.Type === 'Series', at = target ? text.place(target) : 0
    const words = isShow ? `${at ? 'Resume' : 'Play'} ${target ? text.code(target) : ''}` : at && text.seconds(target) ? `Resume, ${text.left(text.seconds(target) - at)}` : 'Play'
    const round = (name, run, isOn) => ({ el: h('div', `button round ${isOn ? 'on' : name === 'check' ? 'quiet' : ''}`, icon(name)), run })
    const data = item.UserData || {}
    // The same buttons stay, or they'd blink each time the server says what was known.
    const drawn = JSON.stringify([words, !!at, !!data.Played, !!data.IsFavorite, !!target])
    // What's here by the time it's pressed can be newer than what was drawn.
    const mark = (key, send) => () => {
      const { item } = this, data = item.UserData || {}
      item.UserData = Object.assign({}, data, { [key]: !data[key] }, key === 'Played' ? { PlaybackPositionTicks: 0 } : {})
      this.drawActions()
      app.client[send](item.Id, !data[key]).then(changed, () => { item.UserData = data; this.drawActions() })
    }
    if (this.drawn === drawn) return
    this.drawn = drawn
    this.actions.set([
      { el: h('div', 'button', icon('play'), words.trim()), run: () => { if (this.target) play(this.target) } },
      at ? round('again', () => play(this.target, { from: 0 })) : null,
      round('check', mark('Played', 'setPlayed'), data.Played),
      round('heart', mark('IsFavorite', 'setFavorite'), data.IsFavorite),
    ])
  }

  // Further down

  show(data) {
    this.data = data
    this.item = data.item
    this.behind.set(data.item)
    this.drawFront()
    if (top() === this) this.getTargetReady()
    if (!data.episodes) return
    this.pending = data
    clearTimeout(this.later)
    // What's further down waits until the page is there, or until someone goes there.
    const left = this.openedAt + 450 - Date.now()
    if (this.isWhole || this.place.season || left <= 0) this.showRest(); else this.later = setTimeout(() => this.showRest(), left)
  }
  showRest() {
    const data = this.pending
    if (!data) return
    this.pending = null
    clearTimeout(this.later)
    this.behind.finish()
    const isFirst = !this.isWhole
    this.isWhole = true
    const { item } = data, row = (key, options) => {
      if (this[key]) return this[key].set(options.items)
      if (options.items.length) this[key] = this.add(new Row(Object.assign({ focused: pointedAt, sleeps: true }, options)))
    }
    if (isFirst) {
      const tagline = item.Taglines && item.Taglines[0]
      if (tagline || item.Overview) this.add(new About(tagline, item.Overview || ''))
      else { this.scroll.appendChild(h('div', 'about')); this.places.clear() }
    }
    if (data.seasons.length) this.showSeasons(data)
    row('cast', { title: 'Cast and crew', items: credits(item.People || []), shape: 'person', focused: null, draw: (x) => ({ picture: art.poster(x, posterWidth()), title: x.Name, line: x.roles.join(', ') }), open: show })
    const others = () => {
      // The page may be gone by then, or know more.
      if (!app.pages.includes(this) || data !== this.data) return
      row('extras', { title: 'Extras', items: data.extras, shape: 'wide', draw: (x) => ({ picture: art.wide(x, wideWidth()), title: x.Name, line: text.seconds(x) ? text.runtime(text.seconds(x)) : '' }), open: play, focused: null })
      if (data.similar.length) row('similar', { title: 'More like this', items: data.similar, shape: shapeOf(data.similar[0]), draw: (x) => cardFor(x)(x), open: show })
      this.wakeNear()
    }
    // A few at a time, so that a button pressed in between is heard.
    if (isFirst) setTimeout(others, 120); else others()
    if (isFirst && this.place.season && this.row) this.focus(this.row); else this.wakeNear()
  }
  showSeasons(data) {
    const wanted = this.season || this.place.season || data.season
    this.season = data.seasons.some((x) => x.Id === wanted) ? wanted : data.season
    if (!this.seasons) {
      this.seasons = this.add(new Buttons([], 'seasons'))
      this.row = this.add(new Row({
        items: [], shape: 'wide', hasText: true, sleeps: true, open: (x) => { if (!isMissing(x)) play(x) }, hold: (x) => { if (!isMissing(x)) this.markEpisode(x) }, focused: (x) => { if (!isMissing(x)) getReady(x) },
        draw: (x) => ({ picture: art.wide(x, 530), title: `${x.IndexNumber == null ? '' : `${x.IndexNumber}. `}${x.Name}`, line: text.place(x) ? text.left(text.seconds(x) - text.place(x)) : text.seconds(x) ? text.runtime(text.seconds(x)) : '', text: isMissing(x) ? 'Not on the server' : x.Overview || ' ', progress: text.progress(x), isPlayed: text.isPlayed(x), isDim: isMissing(x) }),
      }))
    }
    const pressSeason = (x) => { this.season = x.Id; this.seasons.refresh(); this.showEpisodes() }
    this.seasons.set(data.seasons.map((x) => ({ el: h('div', 'button', x.Name), run: () => { pressSeason(x); this.key('down') }, isOn: () => this.season === x.Id, focused: () => { if (this.season !== x.Id) pressSeason(x) } })))
    this.seasons.refresh()
    if (this.season === data.season) this.fillEpisodes(data.episodes)
    else this.showEpisodes()
  }
  showEpisodes() {
    const { season } = this
    clearTimeout(this.seasonTimer)
    this.seasonTimer = setTimeout(() => {
      load(`episodes ${season}`, () => episodesOf(this.item.Id, season), (list) => { if (season === this.season) this.fillEpisodes(list) }).catch(() => {})
    }, 120)
  }
  fillEpisodes(list) {
    const isOther = this.filled !== this.season
    this.filled = this.season
    if (isOther) { this.row.at = 0; this.row.shift = 0; this.row.wasHere = false }
    this.row.set(list)
    // A season opens at the episode to carry on with.
    if (isOther && !this.row.hasFocus) {
      const wanted = this.place.episode || (this.data.upNext && this.data.upNext.Id), at = list.findIndex((x) => x.Id === wanted)
      if (at >= 0) { this.row.startAt(at); this.row.wasHere = true }
    }
  }
  /** Holding OK on an episode marks it as watched, or as not. */
  markEpisode(episode) {
    const on = !text.isPlayed(episode)
    const list = this.row.items.map((x) => (x.Id === episode.Id ? Object.assign({}, x, { UserData: Object.assign({}, x.UserData, { Played: on, PlaybackPositionTicks: 0 }) }) : x))
    this.row.set(list)
    app.client.setPlayed(episode.Id, on).then(() => { changed(); this.shown() }, () => {})
  }
}
