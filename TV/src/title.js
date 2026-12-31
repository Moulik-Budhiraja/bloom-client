// A film's or show's own page: its art behind everything, and the details further down over the same art out of focus.
import { app, close, open, trouble, canRetry, changed, load, retry, SHORT, startOver, swap, top } from './app.js'
import * as art from './art.js'
import { TICKS } from './api.js'
import { external, showDetails, webAddress } from './details.js'
import { playOn } from './devices.js'
import { addToPlaylist } from './listen.js'
import { downloadAction } from './offline.js'
import { openTaste, tasteSimilar } from './taste.js'
import { isConnected, similarSeerr, pathFor } from './seerrClient.js'
import { requestSeerr } from './seerr.js'
import { collectionAction, queueActions } from './actions.js'
import { view } from './viewer.js'
import { soft } from './blur.js'
import { arrive, decoded, depart } from './motion.js'
import { isLocal, prefs } from './preferences.js'
import { playTheme, stopTheme } from './theme.js'
import * as text from './text.js'
import { Buttons, button, h, icon, Menu, Page, put, Row } from './ui.js'
import { cardFor, pointedAt, posterWidth, shapeOf, show, wideWidth } from './pages.js'
import { drop, play, ready } from './player.js'

/** The server goes by the account's setting for those that are missing, and this TV may have its own. */
const episodesOf = (id, season) => (prefs.DisplayMissingEpisodes && isLocal('DisplayMissingEpisodes') ? app.client.episodesWithMissing(id, season) : app.client.episodes(id, season, prefs.DisplayMissingEpisodes))

/** Everything a title's page shows. `early` gets what the first screen needs before the rest is here. What the server can't be asked for stays as it was in `old`. */
export async function titleData(item, early = () => {}, old) {
  let isShort = false, isGuess = false
  const { client } = app, last = Object.assign({ seasons: [], similar: [], extras: [], episodes: [] }, old), lastNext = last.upNext ? [last.upNext] : [], isShow = item.Type === 'Series'
  const series = isShow ? item.Id : item.Type === 'Episode' && item.SeriesId
  const quiet = (p, before) => p.catch((e) => { if (!e.isAway) return []; isShort = true; return before })
  // Without an answer to one of these, the episode to carry on with is only a guess.
  const guessing = (p) => quiet(p.catch((e) => { isGuess = isGuess || e.isAway; throw e }), lastNext)
  const others = Promise.all([
    quiet(tasteSimilar(item), last.similar),
    quiet(client.extras(item.Id), last.extras),
    quiet(client.extras(item.Id, 'LocalTrailers'), last.trailers || []),
    client.collections ? quiet(client.collections(item.Id), last.collections || []) : [],
  ])
  const [all, seasons, half, next] = await Promise.all([
    client.item(item.Id),
    series ? quiet(client.seasons(series, prefs.DisplayMissingEpisodes), last.seasons) : [],
    isShow ? guessing(client.items({ parentId: item.Id, recursive: true, includeItemTypes: 'Episode', isMissing: false, limit: 1, filters: 'IsResumable', sortBy: 'DatePlayed', sortOrder: 'Descending' }).then((x) => x.Items)) : [],
    isShow ? guessing(client.nextUp(item.Id)) : [],
  ])
  let upNext = half[0] || next[0] || null
  // One that's half watched comes before any other, and what was known the last time is as good as it was then.
  if (half !== lastNext && half[0] || lastNext.length && !last.isGuess) isGuess = false
  if (isShow && !upNext) {
    const list = await quiet(client.items({ parentId: item.Id, recursive: true, includeItemTypes: 'Episode', isMissing: false, limit: 40, sortBy: 'ParentIndexNumber,IndexNumber' }).then((x) => x.Items), lastNext)
    if (list === lastNext && lastNext.length) isGuess = !!last.isGuess
    upNext = list.find((x) => x.ParentIndexNumber !== 0) || list[0] || null
  }
  if (item.Type === 'Episode') upNext = item
  const season = seasons.find((x) => upNext && x.Id === upNext.SeasonId) || seasons.find((x) => x.IndexNumber !== 0) || seasons[0]
  // The full metadata stays in memory on this page only. Lists and the home cache keep their smaller cards.
  const show = all && all.Id && all.Type ? all : Object.assign({}, item, all)
  const summary = { item: show, upNext, seasons, season: season ? season.Id : null, similar: [], extras: [] }
  // Without its episodes there's enough for the first screen.
  if (season) early({ ...summary, isGuess, episodes: null })
  const episodes = season ? await quiet(episodesOf(series, season.Id), last.season === season.Id && last.episodes ? last.episodes : []) : []
  const data = { ...summary, isGuess, episodes }
  early(data)
  const [similar, extras, trailers, collections] = await others
  return Object.assign({}, data, { similar, extras, trailers, collections }, isShort ? { isShort } : {})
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
    /** What didn't come, to be asked for again. */
    this.lost = new Set()
    const blur = soft(art.hashOf(wanted), 32), isMine = () => key === this.key
    const ask = (width, use) => {
      const go = () => Promise.resolve(art.find(art.backdrop(item, width), width)).then((url) => { if (!isMine()) return; if (url) use(url, lost); else lost() }), lost = () => { if (isMine()) this.lost.add(go) }
      go()
    }
    if (blur) this.put(blur)
    else {
      ask(300, (url, lost) => {
        const image = new Image()
        image.onload = () => { if (isMine()) this.put(blurred(image)) }
        image.onerror = lost
        image.src = url
      })
    }
    if (!this.isCovered) ask(1920, (url, lost) => this.whole(url, art.backdrop(item), lost))
  }
  askForPictures() { const { lost } = this; this.lost = new Set(); if (lost) lost.forEach((ask) => ask()) }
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
  whole(url, original, lost) {
    if (this.sharp) return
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
      image.onerror = () => { if (!this.sharp) lost() }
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
    this.cover = h('div', 'cover')
    this.series = h('div', 'series')
    this.summary = h('p', 'summary')
    this.name = h('div')
    this.facts = h('div', 'facts')
    this.actions = new Buttons([], 'big')
    this.front = h('div', 'front', this.cover, this.series, this.name, this.facts, this.summary, this.actions.el)
    this.scroll.appendChild(this.front)
    this.lines.push(this.actions)
    this.stops = [0, 1080]
    this.drawFront()
  }
  shown(isNew) {
    if (isNew) this.openedAt = Date.now()
    this.drawActions()
    this.load()
    this.getTargetReady()
    this.hum()
  }
  hidden() { this.wantsPlay = false; clearTimeout(this.seasonTimer); drop(); stopTheme() }
  /** The TV has one player, and what it opens ahead would cut off the music. */
  getTargetReady() { if (this.target && !isMissing(this.target) && this.target.Type !== 'Book') ready(this.target, !prefs.showBackdropMusic) }
  hum() { if (!app.listener) playTheme(this.item.Id, () => app.client.theme(this.item.Id)) }
  preferencesChanged(keys) {
    if (keys.includes('showsLogos')) this.drawFront()
    if (top() !== this) return
    if (keys.includes('DisplayMissingEpisodes')) { this.filled = null; this.shown() } else if (keys.includes('showBackdropMusic')) this.hum()
  }
  load() {
    // An answer from a moment ago says nothing about whether the server is there now.
    const again = () => { app.client.forget(); this.load() }
    load(`title ${this.item.Id}`, (early, old) => titleData(this.item, early, old), (data) => { if (app.pages.includes(this)) this.show(data) }).then((data) => retry(this, data && data.isShort && SHORT, again), (e) => {
      this.wantsPlay = false
      if (!this.data) { this.known = null; put(this.facts, h('span', '', e.message)) }
      retry(this, e, again)
    })
  }
  closed() { clearTimeout(this.later); if (this.cancelCover) this.cancelCover() }
  details() {
    const details = showDetails(this.item)
    // Share the title request, even while the seasons are still loading.
    if (!this.data && !this.item.Seerr) app.client.item(this.item.Id).then((full) => {
      if (top() === details && full && full.Id === this.item.Id) details.update(full)
    }, () => {})
  }
  key(key) { this.wantsPlay = false; if (key === 'down') this.showRest(); this.isDue = false; return super.key(key) }
  reveal(isAtOnce) { if (this.line === this.actions) this.scrollTo(0, isAtOnce); else super.reveal(isAtOnce) }
  scrolled(y) { const way = Math.min(1, y / 650); this.behind.amount(way * way * (3 - 2 * way)) }
  /** Back from the details goes to the top first. */
  back() { return this.y > 0 && this.focus(this.actions) }

  /** Its art and its logo too. */
  askForPictures() {
    super.askForPictures()
    this.behind.askForPictures()
    if (!this.coverKey) this.drawFront()
    if (this.isLogoLost) { this.logoKey = null; this.drawName() }
  }

  // The first screen

  drawName() {
    const { item } = this, logo = prefs.showsLogos && item.Type !== 'Episode' ? art.logo(item, 760) : null, wanted = JSON.stringify([logo, item.Name])
    if (this.logoKey !== wanted || !this.hasName) {
      this.logoKey = wanted
      this.hasName = true
      this.isLogoLost = false
      const words = () => {
        if (this.logoKey !== wanted) return
        this.isLogoLost = !!logo
        // While a logo is asked for again the name stays.
        if (this.written !== item.Name) put(this.name, arrive(h('h1', item.Name.length > 26 ? 'long' : '', item.Name)))
        this.written = item.Name
      }
      const url = art.find(logo, 500)
      const show = (found) => {
        if (this.logoKey !== wanted) return
        if (!found) return words()
        const image = h('img', 'logo')
        // A logo without a size of its own, as some drawings have, fills the space there is.
        image.onload = () => { const w = image.naturalWidth || 760, ht = image.naturalHeight || 290, fit = Math.min(640 / w, 270 / ht, w < 500 ? 1.6 : 3); image.style.width = `${Math.round(w * fit)}px`; image.style.height = `${Math.round(ht * fit)}px`; decoded(image, () => { if (this.logoKey === wanted) { this.written = null; put(this.name, arrive(image)) } }) }
        image.onerror = words
        image.src = found
      }
      if (url && url.then) url.then(show); else show(url)
    }
  }
  drawFront() {
    this.drawName()
    const { item } = this, isShow = item.Type === 'Series', seasons = this.data ? this.data.seasons.length : 0
    const episode = item.Type === 'Episode'
    this.series.textContent = episode ? item.SeriesName || '' : ''
    this.summary.textContent = item.Overview || ''
    const cover = !art.backdrop(item, 1920) && art.poster(item, 600)
    if (cover !== this.coverKey && typeof cover === 'string') {
      this.coverKey = cover
      const image = h('img')
      if (this.cancelCover) this.cancelCover()
      this.cancelCover = art.load(image, cover, () => { if (cover === this.coverKey) put(this.cover, arrive(image)) }, () => { this.coverKey = null }, () => this.y < 1080)
    } else if (!cover && this.coverKey) { this.coverKey = null; put(this.cover) }
    const facts = [episode && text.code(item), episode ? text.date(item.PremiereDate) || text.year(item) : text.year(item), isShow && seasons > 1 ? `${seasons} seasons` : '', !isShow && text.seconds(item) ? text.runtime(text.seconds(item)) : '', item.OfficialRating, item.Seerr && item.CommunityRating && item.CommunityRating.toFixed(1), isMissing(item) && 'Not on the server'].filter(Boolean).map(String), before = this.known || []
    // Only what's new comes in, or all of it after a message.
    if (!this.known || facts.join() !== before.join()) put(this.facts, facts.map((x) => { const el = h('span', '', x); return before.includes(x) ? el : arrive(el) }))
    this.known = facts
    this.drawActions()
  }
  get target() { return this.item.Type === 'Series' ? this.data && this.data.upNext : this.item }
  drawActions() {
    const { item, target } = this, isShow = item.Type === 'Series', at = target ? text.place(target) : 0
    const words = isShow ? `${at ? 'Resume' : 'Play'} ${target ? text.code(target) : ''}` : at && text.seconds(target) ? `Resume, ${text.left(text.seconds(target) - at)}` : 'Play'
    const device = app.devices && app.devices.target, book = item.Type === 'Book'
    const canPlay = !isMissing(item) && (!isShow || target || !this.data)
    const label = book ? 'Read' : (words.trim() + (device && device.DeviceName ? ' on ' + device.DeviceName : ''))
    const local = this.data && this.data.trailers && this.data.trailers[0]
    const trailer = (item.RemoteTrailers || []).find((x) => webAddress(x.Url))
    const round = (name, run, isOn) => ({ key: name, el: h('div', `button round ${isOn ? 'on' : name === 'check' ? 'quiet' : ''}`, icon(name)), run })
    const data = item.UserData || {}
    // The same buttons stay, or they'd blink each time the server says what was known.
    const drawn = JSON.stringify([label, !!at, !!data.Played, !!data.IsFavorite, !!target, !!canPlay, !!local, !!trailer, item.SeriesId])
    // What's here by the time it's pressed can be newer than what was drawn.
    const mark = (key, send) => () => {
      const { item } = this, data = item.UserData || {}
      item.UserData = Object.assign({}, data, { [key]: !data[key] }, key === 'Played' ? { PlaybackPositionTicks: 0 } : {})
      this.drawActions()
      app.client[send](item.Id, !data[key]).then(changed, () => { item.UserData = data; this.drawActions() })
    }
    if (this.drawn === drawn) return
    this.drawn = drawn
    const selected = this.actions.list[this.actions.at], option = (key, run) => ({ ...button(key, run), key })
    const buttons = [
      canPlay ? { key: 'play', el: h('div', 'button', book ? null : icon('play'), label), run: () => {
        if (book) return view(this.item)
        if (this.target) play(this.target)
        else this.wantsPlay = true
      } } : null,
      at && canPlay && !book ? round('again', () => play(this.target, { from: 0 })) : null,
      round('check', mark('Played', 'setPlayed'), data.Played),
      round('heart', mark('IsFavorite', 'setFavorite'), data.IsFavorite),
      option('Details', () => this.details()),
      item.Type === 'Episode' && item.SeriesId ? option('Go to show', () => show({ Type: 'Series', Id: this.item.SeriesId, Name: this.item.SeriesName || 'Show' })) : null,
      local || trailer ? option('Trailer', () => {
        const file = this.data && this.data.trailers && this.data.trailers[0]
        if (file) play(file)
        else external('Trailer', this.item.RemoteTrailers.find((x) => webAddress(x.Url)).Url)
      }) : null,
      canPlay && target && !book ? option('Play on', () => playOn(this.target)) : null,
      option('More', () => this.more()),
    ].filter(Boolean)
    if (!canPlay) buttons.unshift(buttons.splice(buttons.findIndex((x) => x.key === 'Details'), 1)[0])
    this.actions.play = () => { if (canPlay) buttons[0].run() }
    if (selected) this.actions.at = Math.max(0, buttons.findIndex((x) => x.key === selected.key))
    this.actions.set(buttons)
  }
  more() {
    const { item, target } = this, isVideo = target && !isMissing(target) && item.Type !== 'Book'
    const sources = item.MediaSources || [], chapters = item.Chapters || []
    const choose = (title, choices) => open(new Menu(title, item.Name, choices, close))
    choose(item.Name, [
      isVideo && sources.length > 1 && ['Versions', () => choose('Versions', sources.map((x, i) => [text.versionName(x, i), () => play(target, { source: x.Id })]))],
      isVideo && chapters.length && ['Chapters', () => choose('Chapters', chapters.map((x, i) => {
        const from = (x.StartPositionTicks || 0) / TICKS
        return [text.clock(from) + '    ' + (x.Name || 'Chapter ' + (i + 1)), () => play(target, { from })]
      }))],
      (isVideo || item.Type === 'Book') && downloadAction(target),
      ...(isVideo ? queueActions(item, target) : []),
      isVideo && ['Add to playlist', () => addToPlaylist(target)],
      collectionAction(item),
      item.Type === 'Series' && isConnected() && pathFor(item) && ['Request more seasons', () => requestSeerr(item)],
      ['Your taste', () => openTaste(item)],
    ])
  }

  // Further down

  show(data) {
    this.data = data
    this.item = data.item
    this.behind.set(data.item)
    this.drawFront()
    if (this.wantsPlay && top() === this) {
      this.wantsPlay = false
      if (this.target) play(this.target)
      else open(trouble('No episodes available.', [button('Back', close)]))
    }
    if (top() === this && !app.player) this.getTargetReady()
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
    // What didn't come the first time goes in before the row called `next`.
    const { item } = data, row = (key, options, next) => {
      if (this[key]) return this[key].set(options.items)
      if (options.items.length) this[key] = this.add(new Row(Object.assign({ focused: pointedAt, sleeps: true }, options)), this[next])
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
      row('extras', { title: 'Extras', items: data.extras, shape: 'wide', draw: (x) => ({ picture: art.wide(x, wideWidth()), title: x.Name, line: text.seconds(x) ? text.runtime(text.seconds(x)) : '' }), open: play, focused: null }, 'similar')
      row('collections', { title: 'Collections', items: data.collections || [], shape: 'poster', draw: (x) => cardFor(x)(x), open: show }, 'similar')
      const related = () => {
        const local = data.similar, known = new Set([item, ...local].map(pathFor))
        const items = local.concat((this.related || []).filter((x) => !known.has(pathFor(x))))
        if (items.length) row('similar', { title: 'More like this', items, shape: shapeOf(items[0]), draw: (x) => cardFor(x)(x), open: show })
        this.wakeNear()
      }
      related()
      this.refreshRelated = related
      if (!this.finding && pathFor(item) && top() === this) {
        this.finding = true
        similarSeerr(item).then((list) => {
          this.related = list
          if (app.pages.includes(this)) this.refreshRelated()
        })
      }
    }
    // A few at a time, so that a button pressed in between is heard.
    if (isFirst) setTimeout(others, 120); else others()
    // When the season it opens at was lost, focus goes there once that's here, unless a button was pressed by then.
    if (this.place.season && this.row && (isFirst || this.isDue)) this.isDue = !this.focus(this.row) && this.season === data.season; else this.wakeNear()
    // What didn't come the first time may have pushed the line with focus down.
    this.reveal(true)
  }
  showSeasons(data) {
    // Until it's known which episode comes next the season is only a guess. It gives way after that, unless someone is there.
    const isGuess = !data.upNext || data.isGuess, isThere = !!this.row && [this.seasons, this.row].includes(this.line), stays = this.season && (!this.isGuessed || isGuess || isThere)
    const wanted = stays ? this.season : this.place.season || data.season
    if (!stays) this.isGuessed = isGuess && !this.place.season
    this.season = data.seasons.some((x) => x.Id === wanted) ? wanted : data.season
    if (!this.seasons) {
      const next = this.cast || this.extras || this.similar
      this.seasons = this.add(new Buttons([], 'seasons'), next)
      this.row = this.add(new Row({
        items: [], shape: 'wide', hasText: true, sleeps: true, open: (x) => { if (this.season !== this.filled) return; if (x.Id === this.item.Id) this.focus(this.actions); else if (this.item.Type === 'Episode') swap(new TitlePage(x)); else show(x) }, hold: (x) => { if (this.season === this.filled && !isMissing(x)) this.markEpisode(x) }, focused: (x) => { if (!isMissing(x)) getReady(x) },
        draw: (x) => ({ picture: art.wide(x, 530), title: `${x.IndexNumber == null ? '' : `${x.IndexNumber}. `}${x.Name}`, line: text.place(x) ? text.left(text.seconds(x) - text.place(x)) : text.seconds(x) ? text.runtime(text.seconds(x)) : '', text: isMissing(x) ? 'Not on the server' : x.Overview || ' ', progress: text.progress(x), isPlayed: text.isPlayed(x), isDim: isMissing(x) }),
      }), next)
    }
    this.row.play = () => { const episode = this.row.items[this.row.at]; if (episode && this.season === this.filled && !isMissing(episode)) play(episode) }
    const pressSeason = (x) => {
      this.season = x.Id
      this.row.el.classList.toggle('waiting', this.filled !== this.season)
      this.isGuessed = false; this.seasons.refresh(); startOver(this.row); this.showEpisodes()
    }
    this.seasons.set(data.seasons.map((x) => ({ el: h('div', 'button', x.Name), run: () => { pressSeason(x); this.key('down') }, isOn: () => this.season === x.Id, focused: () => { if (this.season !== x.Id) pressSeason(x) } })))
    this.seasons.refresh()
    if (this.season === data.season) this.fillEpisodes(data.episodes)
    else this.showEpisodes()
  }
  showEpisodes() {
    const { season } = this, current = () => season === this.season && canRetry(this)
    clearTimeout(this.seasonTimer)
    this.seasonTimer = setTimeout(async () => {
      // The page may have gone away since the retry, or while its copy was on screen.
      if (!current()) return
      let error
      try { await load(`episodes ${season}`, () => episodesOf(this.item.Type === 'Episode' ? this.item.SeriesId : this.item.Id, season), (list) => this.fillEpisodes(list), { current }) } catch (e) { error = e }
      if (current()) retry(this, error, () => this.showEpisodes(), this.row)
    }, 120)
  }
  fillEpisodes(list) {
    const isOther = this.filled !== this.season
    // Without any there's nothing yet that it could begin at.
    this.filled = list.length ? this.season : null
    if (isOther) { this.row.at = 0; this.row.shift = 0; this.row.wasHere = false }
    this.row.el.classList.remove('waiting')
    this.row.set(list)
    // A season opens at the episode to carry on with.
    if (isOther && !this.row.hasFocus) {
      const wanted = this.place.episode || (this.item.Type === 'Episode' && this.item.Id) || (this.data.upNext && this.data.upNext.Id), at = list.findIndex((x) => x.Id === wanted)
      if (at >= 0) { this.row.startAt(at); this.row.wasHere = true }
    }
  }
  /** Holding OK on an episode marks it as watched, or as not. */
  markEpisode(episode) {
    const on = !text.isPlayed(episode)
    const list = this.row.items.map((x) => (x.Id === episode.Id ? Object.assign({}, x, { UserData: Object.assign({}, x.UserData, { Played: on, PlaybackPositionTicks: 0 }) }) : x))
    const previous = this.row.items
    this.row.set(list)
    app.client.setPlayed(episode.Id, on).then(() => { changed(); if (top() === this) this.load() }, () => { if (this.row.items === list) this.row.set(previous) })
  }
}
