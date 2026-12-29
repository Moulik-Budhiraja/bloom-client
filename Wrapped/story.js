// Wrapped: someone's year as a show that plays by itself, with scenes, songs and a few questions. The web page, the TV and the Mac, iPhone and iPad apps all show this one.
import { findCast, loadYears, summarize } from './history.js'
import { at, BLUE, clip, cutout, dice, drawing, fit, GREEN, h, INK, PINK, RED, strip, WHITE, YELLOW } from './paper.js'
import { Film, findScene, makeScene, plain } from './scene.js'
import { Sound } from './sound.js'
import { printPoster } from './poster.js'
import * as show from './slides.js'

const SHEETS = ['right', 'down', 'left', 'up']
const ICONS = {
  close: '<path d="M5 5l14 14M19 5L5 19"/>',
  loud: '<path class="w-solid" d="M3 9v6h4l5 4.500V4.500L7 9z"/><path d="M15.500 8.500a5 5 0 0 1 0 7M18 6a8.500 8.500 0 0 1 0 12"/>',
  quiet: '<path class="w-solid" d="M3 9v6h4l5 4.500V4.500L7 9z"/><path d="M16 9.500l5 5M21 9.500l-5 5"/>',
  pause: '<path class="w-solid" d="M6 4h4v16H6zM14 4h4v16h-4z"/>',
}
const icon = (name) => `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`
const prefersStill = () => !!window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches

/**
 * `host` is the app around it: `{ user, name, device, moments, isTV, fetch(path, query), remove(path, query), picture(path, query), save(blob, name), began(), close() }`.
 * `fetch` gives a response or fails, `picture` gives an address that works by itself, and `save` and `began` don't have to be there.
 */
export class Story {
  constructor(root, host) {
    Object.assign(this, { root, host, years: [], heard: [], at: -1, clock: 0, isPaused: false, isMuted: false, isGone: false, turn: 0, records: new Map() })
    this.roll = dice(Date.now())
    this.sound = new Sound()
    this.film = new Film({ playing: () => this.filmPlays(), failed: () => this.filmFailed() })
    root.classList.add('wrapped-show')
    if (host.isTV) root.classList.add('w-tv')
    if (prefersStill()) root.classList.add('w-calm')
    this.stage = h('div', 'w-stage')
    this.bars = h('div', 'w-bars')
    this.tag = h('div', 'w-song')
    this.controls = h('div', 'w-controls')
    this.head = h('header', '', this.bars, h('div', 'w-top', this.tag, this.controls))
    this.edges = h('div', 'w-edges')
    root.appendChild(this.edges)
    if (!host.isTV) {
      this.muter = this.control('loud', 'Mute', () => this.mute(!this.isMuted))
      this.controls.appendChild(this.control('close', 'Close', () => host.close()))
    }
    root.appendChild(this.film.el)
    this.pauseSign = h('div', 'w-paused-sign')
    this.pauseSign.innerHTML = icon('pause')
    root.appendChild(this.stage)
    root.appendChild(this.pauseSign)
    root.appendChild(this.head)
    this.listen()
    this.measure()
    this.frame = this.frame.bind(this)
    requestAnimationFrame(this.frame)
    this.load()
  }
  control(name, title, run) {
    const el = h('button', 'w-control')
    el.innerHTML = icon(name)
    el.title = title
    el.setAttribute('aria-label', title)
    el.addEventListener('click', run)
    this.controls.appendChild(el)
    return el
  }

  // MARK: The size of things

  measure() {
    // What a phone's camera and its line at the foot take away. Only the colour goes there.
    const edge = window.getComputedStyle ? window.getComputedStyle(this.edges) : {}, [top, right, foot, left] = ['Top', 'Right', 'Bottom', 'Left'].map((side) => parseFloat(edge[`padding${side}`]) || 0), bottom = Math.max(0, foot - 14)
    // A TV makes its pages before they're on the screen.
    const w = (this.root.clientWidth || window.innerWidth) - left - right, height = (this.root.clientHeight || window.innerHeight) - top - bottom, tall = w / height < 0.82
    const u = tall ? Math.min(w / 390, height / 760) : Math.min(height / 720, w / 1120)
    Object.assign(this, { tall, u, left, top, W: Math.ceil(w / u), H: Math.ceil(height / u), pad: { t: top / u, r: right / u, b: bottom / u, l: left / u } })
    this.stage.style.left = `${left}px`
    this.stage.style.top = `${top}px`
    this.stage.style.width = `${this.W}px`
    this.stage.style.height = `${this.H}px`
    this.stage.style.webkitTransform = this.stage.style.transform = `scale(${u})`
    this.head.style.fontSize = `${Math.max(tall ? 0.95 : 0.8, u) * 10}px`
    // A phone on its side has little room above the words.
    this.head.style.marginTop = !tall && u < 0.7 ? '-5px' : ''
    this.head.style.padding = `${top}px calc(1.6em + ${right}px) 0 calc(1.6em + ${left}px)`
    this.root.style.setProperty('--w-left', `${left}px`)
    this.root.style.setProperty('--w-right', `${right}px`)
  }
  resized() {
    const { W, H, u, left, top } = this
    this.measure()
    if (W === this.W && H === this.H && u === this.u && left === this.left && top === this.top) return
    if (this.current) this.draw(this.current, true)
  }

  // MARK: What the person presses

  listen() {
    const { root } = this, stop = this.stops = []
    const on = (to, name, run, options) => { to.addEventListener(name, run, options); stop.push(() => to.removeEventListener(name, run, options)) }
    on(window, 'resize', () => { clearTimeout(this.sizing); this.sizing = setTimeout(() => this.resized(), 120) })
    on(document, 'visibilitychange', () => { if (document.hidden) this.sleep(); else this.wake() })
    if (this.host.isTV) return
    // An app may only know what the camera takes away once the page is on its screen.
    if (window.ResizeObserver) {
      const watcher = new ResizeObserver(() => { if (!this.isGone) this.resized() })
      watcher.observe(this.edges, { box: 'border-box' })
      stop.push(() => watcher.disconnect())
    }
    let down = null
    const isButton = (event) => event.target.closest && event.target.closest('button')
    on(root, 'pointerdown', (event) => {
      if (isButton(event) || event.button > 0) return
      down = { x: event.clientX, y: event.clientY, wasPaused: this.isPaused }
      down.timer = setTimeout(() => { if (down) { down.isHeld = true; if (!down.wasPaused) this.pause(true) } }, 260)
    })
    const up = (event) => {
      if (!down) return
      const { x, y, isHeld, wasPaused, timer } = down, isTap = Math.abs(event.clientX - x) < 14 && Math.abs(event.clientY - y) < 14
      clearTimeout(timer)
      down = null
      if (isHeld) { if (!wasPaused) this.pause(false); return }
      if (event.type === 'pointercancel') return
      if (!isTap) { if (Math.abs(event.clientX - x) > 50) this.step(event.clientX < x ? 1 : -1); return }
      if (this.isPaused) this.pause(false)
      else this.step(event.clientX < root.clientWidth * 0.3 ? -1 : 1)
    }
    on(root, 'pointerup', up)
    on(root, 'pointercancel', up)
  }
  /** Gives whether the key did something. */
  key(name) {
    const { stage } = this
    if (name === 'pause' || name === 'play' || name === 'space') { if (this.current && this.current.waits) { if (name !== 'pause') this.press() } else this.pause(name === 'space' ? !this.isPaused : name === 'pause'); return true }
    if (name === 'mute') { this.mute(!this.isMuted); return true }
    const list = stage.choices || [], step = { left: -1, right: 1, up: -(this.columns(list) || 1), down: this.columns(list) || 1 }[name]
    if (name === 'ok') { if (list.length) this.press(); else if (this.isPaused) this.pause(false); else if (this.current && this.current.isQuestion) this.step(1); else this.pause(true); return true }
    if (!step) return false
    if (!list.length) { if (name === 'left' || name === 'right') this.step(step); return true }
    const now = list.findIndex((x) => x.el === stage.focused), to = now < 0 ? 0 : now + step
    if (to >= 0 && to < list.length) this.focus(list[to])
    else if (this.at > 0 && !this.current.waits && (name === 'left' || name === 'right')) this.step(step)
    return true
  }
  columns(list) { if (list.length < 3) return 0; const top = list[0].el.getBoundingClientRect().top; const n = list.findIndex((x) => Math.abs(x.el.getBoundingClientRect().top - top) > 60); return n < 0 ? 0 : n }
  focus(choice) {
    const { stage } = this
    for (const one of stage.choices) one.el.classList.toggle('w-f', one === choice)
    stage.focused = choice && choice.el
    if (choice && !this.host.isTV) choice.el.focus({ preventScroll: true })
  }
  press() { const { stage } = this, one = (stage.choices || []).find((x) => x.el === stage.focused) || (stage.choices || [])[0]; if (one) one.run() }
  mute(isMuted) { this.isMuted = isMuted; this.sound.mute(isMuted); this.film.mute(isMuted); if (this.muter) { this.muter.innerHTML = icon(isMuted ? 'quiet' : 'loud'); this.muter.title = isMuted ? 'Unmute' : 'Mute'; this.muter.setAttribute('aria-label', this.muter.title) } }
  pause(isPaused) {
    if (this.isPaused === isPaused || (this.current && this.current.waits && isPaused)) return
    this.isPaused = isPaused
    this.root.classList.toggle('w-paused', isPaused)
    this.sound.pause(isPaused)
    if (this.filming) { if (isPaused) this.film.pause(); else this.film.play() }
    else if (!isPaused && this.current && this.current.isScene) { this.clock = 0; this.current.shutter.classList.remove('w-open'); this.startFilm(this.current) }
  }
  /** Something else is in front, or nobody can see it. */
  sleep() {
    this.pause(true)
    this.sound.pause(true)
    // A TV can only show one video at a time, and whatever is in front may need that.
    if (this.host.isTV) this.stopFilm()
  }
  wake() { this.resized(); if (!this.isPaused) this.sound.pause(false) }

  // MARK: What there is to show

  get(path, query) { return this.host.fetch(path, query).then((answer) => answer.json()) }
  async load() {
    const turn = ++this.turn, isWanted = () => this.turn === turn && !this.isGone
    this.say('')
    try {
      const fonts = document.fonts ? Promise.race([Promise.all([document.fonts.load('900 40px "Londrina Solid"'), document.fonts.load('700 20px "Instrument Sans", Instrument')]), new Promise((resolve) => setTimeout(resolve, 2500))]).catch(() => {}) : null
      const [years] = await Promise.all([loadYears((path, query) => this.get(path, query), this.host.user, isWanted), fonts])
      if (!isWanted()) return
      this.years = years
    } catch (error) {
      if (isWanted()) this.say('Couldn’t load your watch history.', 'Try again', () => this.load())
      return
    }
    if (!this.years.length) return this.say('No watched movies or episodes with a play date yet.', 'Back', () => this.host.close())
    this.pick(this.years[0].year)
  }
  /** One line in the middle, for when there's no show. */
  say(text, button, run) {
    this.clear()
    this.bars.textContent = ''
    const { W, H, tall } = this, slide = { color: RED, waits: true, silent: true, draw: (s) => {
      if (!text) { const box = s.add(drawing(160, 160, [[[[80, 6], [150, 60], [126, 148], [34, 150], [8, 62]], YELLOW]]), { x: W / 2 - 80, y: H / 2 - 80, w: 160, h: 160, move: 'late' }); box.firstChild.classList.add('w-turning'); return }
      s.add(cutout(text, tall ? 46 : 72, s.roll, { color: WHITE, center: true, step: 12, wild: 0.6 }), { x: tall ? 24 : W / 2 - 420, y: H / 2 - 150, w: tall ? W - 48 : 840 })
      const el = h('button', 'w-big', button)
      el.style.color = WHITE
      const line = h('div', 'w-line', el)
      line.style.justifyContent = 'center'
      s.add(line, { x: 0, y: H / 2 + 50, w: W, move: 'rise', delay: 300 })
      s.choose([{ el, run }])
    } }
    this.enter(slide)
  }

  /** Opens a year at its first page. */
  pick(year) {
    const data = this.data = summarize(this.years.find((x) => x.year === year))
    this.cast = []
    this.heard = []
    this.records.clear()
    this.scenes = []
    this.spare = this.roll.shuffle(this.candidates(data))
    this.finding = null
    this.songs = this.pickSongs(data)
    const turn = ++this.turn
    this.casting = Promise.all([findCast((path, query) => this.get(path, query), this.host.user, data.movies, () => this.turn === turn && !this.isGone).then((cast) => { if (this.turn === turn) this.cast = cast }), this.fillShows(data.shows.slice(0, 12))]).catch(() => {})
    this.slides = [show.cover(data, this)]
    this.at = -1
    this.bars.textContent = ''
    this.sound.stop()
    this.go(0)
    this.found = this.findScenes()
    // The wall that comes first has a lot of posters, and a server can need a while to make them.
    clearTimeout(this.fetching)
    this.fetching = setTimeout(() => { this.ahead = data.movies.concat(data.shows.map((x) => x.item)).filter(show.hasPoster).slice(0, 48).map((item) => this.image(...this.posterOf(item, this.tall ? 104 : 140))) }, 900)
  }
  /** Episodes only say so much about their show. */
  async fillShows(shows) {
    if (!shows.length) return
    const { Items } = await this.get('/Items', { userId: this.host.user, ids: shows.map((x) => x.item.Id).join(), fields: 'ProviderIds', enableImageTypes: 'Primary,Backdrop', enableUserData: false })
    for (const { item } of shows) { const whole = (Items || []).find((x) => x.Id === item.Id); if (whole) Object.assign(item, { ImageTags: whole.ImageTags, BackdropImageTags: whole.BackdropImageTags, ProviderIds: whole.ProviderIds }) }
  }
  pickSongs({ movies, shows }) {
    const known = (item) => (this.moments(item) || {}).song, all = movies.filter(known), often = all.slice(0, Math.max(6, Math.ceil(all.length / 3)))
    return { theme: this.roll.shuffle(often.concat(shows.map((x) => x.item).filter(known).slice(0, 2))), all, used: new Set() }
  }
  /** What the list knows about a title. */
  moments(item) {
    const id = item.ProviderIds && (item.ProviderIds.Tmdb || item.ProviderIds.tmdb), { moments } = this.host, one = id && moments[`${item.Type === 'Movie' ? 'movie' : 'tv'}/${id}`]
    if (one) return one
    if (!this.byName) { this.byName = new Map(); for (const key of Object.keys(moments)) this.byName.set(`${key.split('/')[0]} ${moments[key].title.toLowerCase()} ${key[0] === 'm' ? moments[key].year : ''}`, moments[key]) }
    return this.byName.get(item.Type === 'Movie' ? `movie ${(item.Name || '').toLowerCase()} ${item.ProductionYear}` : `tv ${(item.Name || '').toLowerCase()} `)
  }
  songOf(item) { return item ? Object.assign({ title: item.Name }, (this.moments(item) || {}).song) : null }
  /** Everything of this year that has a scene worth seeing. Of a show only what was watched counts. */
  candidates({ movies, shows }) {
    const all = []
    for (const item of movies) for (const moment of ((this.moments(item) || {}).moments || [])) all.push({ item, moment })
    for (const { item, episodes } of shows) for (const moment of ((this.moments(item) || {}).moments || [])) {
      const episode = episodes.find((x) => x.ParentIndexNumber === moment.season && x.IndexNumber === moment.episode)
      if (episode) all.push({ item: episode, moment, show: item.Id })
    }
    return all
  }
  /** Looks for scenes, until there's one for each place in the show and one to spare. */
  async findScenes() {
    if (!Film.Source) return
    const turn = this.turn, mine = this.finding = {}, top = this.data.shows[0], isWanted = () => this.turn === turn && this.finding === mine && !this.isGone
    const look = async (list, most) => {
      let found = 0
      for (const one of list) {
        if (found >= most) break
        if (this.scenes.some((x) => x.item.Id === one.item.Id)) continue
        const scene = await findScene((path, query) => this.get(path, query), this.host.user, one.item, one.moment).catch(() => null)
        if (!isWanted()) return
        if (!scene) continue
        found++
        scene.show = one.show
        this.scenes.push(scene)
        // What takes the server long waits for what doesn't.
        if (!scene.isHeavy) this.make(scene)
      }
    }
    await look(this.spare.filter((x) => !x.show), 5)
    if (isWanted() && top) await look(this.spare.filter((x) => x.show === top.item.Id), 1)
    if (!isWanted()) return
    this.finding = null
    for (const scene of this.scenes) this.make(scene)
  }
  /** Has the server make a scene once it's done with the one before. */
  make(scene) {
    if (scene.making) return scene.making
    const turn = this.turn, isWanted = () => this.turn === turn && !this.isGone
    const run = async () => {
      if (!isWanted()) return
      try { await makeScene(scene, this.host, this.host.isTV ? 1920 : this.tall ? 960 : 1280, isWanted) } catch (e) { scene.isBroken = true }
    }
    scene.making = this.queue = (this.queue || Promise.resolve()).then(run)
    return scene.making
  }

  // MARK: The show

  begin() {
    if (this.host.began) this.host.began()
    this.sound.unlock()
    this.film.unlock()
    this.mute(this.isMuted)
    this.plan()
    this.go(1)
  }
  again() { this.stopFilm(); this.sound.stop(); this.pick(this.data.year); this.begin() }
  /** Puts the slides in order. What isn't there yet, such as a scene, is asked for when its turn comes. */
  plan() {
    const { data, roll } = this, { movies } = data, pool = () => this.scenes.filter((x) => !x.isTaken && !x.isBroken)
    const isMovie = (x) => !x.show && x !== this.lineScene, isShow = (x) => !!x.show
    const known = roll.shuffle(movies.filter((x) => (this.moments(x) || {}).song && show.hasPoster(x) && !(data.favorite && x.Id === data.favorite.item.Id))), asked = known[0], wrong = asked && show.others(asked, movies, roll, this.moments(asked).song.name)
    const quiz = asked && wrong.length > 1 ? this.lazy(async () => { const record = await this.sound.load(this.songOf(asked)); return record && show.songQuiz(asked, wrong, record) }, { name: 'song', color: PINK }) : null
    if (asked) this.songs.used.add(asked.Id)
    this.askedSong = asked
    // A line to guess, and then the scene it's from.
    const line = this.lazy(async () => {
      const fits = (x) => isMovie(x) && x.say && x.say.length > 7 && x.say.length < 70 && !show.isGivenAway(x) && show.others(x.item, movies, roll, x.say).length > 1
      const next = () => pool().find((x) => fits(x) && x.film) || pool().find(fits)
      if (!next()) await this.found
      // Whoever has guessed wants to see it right away, so it's asked once the scene is there.
      while ((this.lineScene = next() || null)) {
        const one = this.lineScene
        await this.make(one)
        if (one.film) return show.lineQuiz(one, show.others(one.item, movies, roll, one.say))
        if (!one.isBroken) return null
      }
      return null
    }, { name: 'line', color: BLUE })
    const star = this.lazy(async () => { await this.casting; return show.star(data, this) }, { name: 'star', color: GREEN })
    this.lineScene = null
    this.slides = [
      this.slides[0], show.leader(), show.count(data), show.hours(data), show.scenery(isMovie, RED), show.months(data), show.genres(data), quiz, show.favorite(data), star,
      line, show.scenery((x) => x === this.lineScene, PINK, line), show.show(data), show.scenery(isShow, YELLOW), show.scenery(isMovie, GREEN), show.ages(data), show.credits(data, this), show.scenery(isMovie, BLUE), show.ending(data, this),
    ].filter(Boolean)
    this.line()
  }
  /** A slide that needs something first. */
  lazy(make, looks) { return { ...looks, make } }
  /** Fetches what the next slides need. */
  prepare() {
    for (let i = this.at + 1; i <= this.at + 3 && i < this.slides.length; i++) {
      const slide = this.slides[i]
      if (slide.make && !slide.making) slide.making = slide.make().catch(() => null).then((made) => { slide.made = made || false })
      const song = this.songFor(slide.made || slide)
      if (song) this.sound.load(song)
    }
    const next = this.nextTheme()
    if (next) this.sound.load(this.songOf(next))
    this.lookAhead()
  }
  /** Makes the next slides where nobody sees it, so that their pictures are there in time. A server needs a while for each size it's asked for first. */
  lookAhead() {
    clearTimeout(this.looking)
    this.looking = setTimeout(() => {
      const next = this.slides.slice(this.at + 1, this.at + 5).map((x) => x.made || x).filter((x) => x.draw && !x.isScene && !x.waits && !x.isAside)
      // One with a whole pile of them needs more time than that.
      const pile = this.slides.slice(this.at + 1).find((x) => x.isPile)
      for (const slide of next.slice(0, 2).concat((this.at > 2 && pile) || [])) if (!slide.ahead) slide.ahead = this.compose(slide, true).el
    }, 1300)
  }
  songFor(slide) { return slide.of && !slide.record ? this.songOf(slide.of) : null }
  nextTheme() { return this.songs.theme.find((x) => !this.songs.used.has(x.Id)) || this.songs.all.find((x) => !this.songs.used.has(x.Id)) }

  step(by) {
    if (!this.current || this.isBusy) return
    if (this.current.waits && by > 0) return
    if (this.isPaused) this.pause(false)
    // An answer comes first.
    if (by > 0 && this.current.isQuestion && !this.current.answer) { this.finish(0); return }
    this.go(this.at + by, by)
  }
  /** Whether there's something to show for a slide by now: `ready`, `coming` or `gone`. */
  stateOf(slide) {
    if (slide.make) return slide.made ? 'ready' : slide.made === false ? 'gone' : 'coming'
    if (!slide.isScene) return 'ready'
    if (slide.scene && !slide.scene.isBroken) return 'ready'
    // The scene of a line never comes before the line.
    if (slide.after && !slide.after.made) return slide.after.made === false ? 'gone' : 'coming'
    const left = this.scenes.filter((x) => !x.isTaken && !x.isBroken && slide.test(x)), scene = slide.scene = left.find((x) => x.film)
    if (scene) { scene.isTaken = true; return 'ready' }
    return this.finding || left.length ? 'coming' : 'gone'
  }
  /** Goes to a slide. Forward it's the next one that's ready, and those that are still coming go after it. */
  go(to, by = 1) {
    const { slides } = this
    let i = Math.max(0, Math.min(to, slides.length - 1))
    if (by < 0) while (i > 0 && (slides[i].isAside || slides[i].make || (slides[i].isScene && (!slides[i].scene || slides[i].scene.isBroken)))) i--
    else {
      // The last one is always ready.
      const coming = []
      let state
      while ((state = this.stateOf(slides[i])) !== 'ready') { const [slide] = slides.splice(i, 1); if (state === 'coming') coming.push(slide) }
      const [chosen] = slides.splice(i, 1), isLast = !!chosen.waits
      // Nothing comes after the end, and a line and the scene it's from stay together.
      slides.splice(i, 0, chosen)
      if (!isLast) slides.splice(chosen.name === 'line' ? i + 2 : i + 1, 0, ...coming)
      if (chosen.make) slides[i] = chosen.made
      if (this.fills) this.line()
    }
    this.at = i
    this.enter(slides[i])
    this.prepare()
  }
  /** One bar at the top for each slide. There are fewer once it's clear that some won't come. */
  line() {
    const wanted = this.slides.map((slide, i) => !!i && !slide.isAside), count = wanted.filter(Boolean).length, bars = Array.from(this.bars.children)
    while (bars.length > count) bars.pop().remove()
    while (bars.length < count) { const bar = h('b', '', h('i')); bars.push(bar); this.bars.appendChild(bar) }
    let n = 0
    this.fills = wanted.map((is) => (is ? bars[n++].firstChild : null))
  }

  clear() { this.stopFilm(); this.current = null; for (const el of Array.from(this.stage.children)) el.remove(); this.stage.choices = null }
  enter(slide) {
    const old = this.layer
    this.stopFilm(false)
    this.current = slide
    this.clock = 0
    slide.end = null
    if (slide.isScene) slide.spokenParts = 0
    this.sheet = SHEETS[(SHEETS.indexOf(this.sheet) + 1) % 4]
    this.draw(slide, false)
    if (old) setTimeout(() => old.remove(), 520)
    if (this.at > 0) this.sound.swish()
    this.pickSong(slide)
    if (slide.isScene) this.startFilm(slide)
    if (this.fills) this.fills.forEach((fill, i) => { if (fill) fill.style.transform = `scaleX(${i < this.at ? 1 : 0})` })
  }
  pickSong(slide) {
    const { sound } = this
    if (slide.isScene) { sound.stop(0.35); return }
    if (slide.silent) { if (slide.name === 'cover') sound.stop(); return }
    const put = (wanted, item, isHidden) => {
      const turn = this.current
      Promise.resolve(wanted).then((record) => { if (!record || this.current !== turn || this.isGone) { if (!record && item) this.songs.used.add(item.Id); return } sound.play(record); if (!isHidden) this.tell(record.song, item) })
    }
    if (slide.record) { this.tell(null); put(slide.record, null, true); return }
    if (slide.of) { this.songs.used.add(slide.of.Id); const song = this.songFor(slide), turn = this.current; sound.load(song).then((record) => { if (this.current !== turn) return; if (record) put(record, slide.of); else if (sound.left < 3) this.playTheme(put) }); return }
    if (sound.left > (slide.ms || 8000) / 1000 * 0.6 && !this.wasSpecial) return
    this.playTheme(put)
  }
  playTheme(put) { const item = this.nextTheme(); if (!item) return; this.songs.used.add(item.Id); put(this.sound.load(this.songOf(item)), item) }
  /** Says what's playing for a moment. */
  tell(song, item) {
    clearTimeout(this.telling)
    this.tag.classList.remove('w-on')
    if (!song) return
    if (!this.heard.some((x) => x.id === song.id)) this.heard.push(song)
    this.telling = setTimeout(() => {
      this.tag.textContent = ''
      this.tag.appendChild(h('span', '', '♪ ', h('b', '', song.name), item && plain(item.Name) !== plain(song.name) ? `  ${item.Name}` : ''))
      this.tag.classList.add('w-on')
      this.telling = setTimeout(() => this.tag.classList.remove('w-on'), 4600)
    }, 500)
  }
  /** Ends a question early, or a slide a while from now. */
  finish(ms) { const { current } = this; if (current.isQuestion && !current.answer) { this.clock = Math.max(this.clock, current.ms - 4500); return } current.end = this.clock + ms }

  // MARK: Scenes

  startFilm(slide) {
    const { scene } = slide
    this.stopFilm()
    this.filming = { scene, slide, since: Date.now() }
    // The sheet is still on its way.
    this.film.open(scene)
    this.placeFilm(slide)
    this.film.mute(this.isMuted)
    this.film.play()
  }
  placeFilm(slide) {
    const { u, film } = this, hole = slide.hole(this), w = hole.w * u + 2, height = hole.h * u + 2, bars = Math.max(film.bars, 0.012), over = height * bars / (1 - 2 * bars), side = over * w / height
    // The paper around the hole covers what's outside of it, and that's where black bars go. Many films have a dark line at the edge.
    at(film.el, Math.floor(hole.x * u + this.left - 1 - side), Math.floor(hole.y * u + this.top - 1 - over), Math.ceil(w + side * 2), Math.ceil(height + over * 2))
  }
  filmPlays() {
    const { filming } = this
    if (!filming) return
    if (this.film.look()) this.placeFilm(filming.slide)
    if (filming.isOn) return
    // It isn't seen until its bars are gone, unless it's too dark to tell.
    if (!filming.playsSince) filming.playsSince = Date.now()
    if (!this.film.hasLooked && Date.now() - filming.playsSince < 700) return
    filming.isOn = true
    this.root.classList.add('w-filming')
    const { slide } = filming, wait = Math.max(0, 480 - (Date.now() - filming.since))
    setTimeout(() => { if (this.filming === filming && slide.shutter) slide.shutter.classList.add('w-open') }, wait)
  }
  filmFailed() { const { filming } = this; if (filming) { filming.scene.isBroken = true; if (!filming.isOn) this.go(this.at + 1); else this.current.end = this.clock } }
  stopFilm(isCovered = true) {
    const { filming } = this
    clearTimeout(this.emptying)
    this.filming = null
    if (filming) this.film.pause()
    // Its last picture stays until the next slide lies over it.
    if (filming && !isCovered) { this.emptying = setTimeout(() => this.stopFilm(), 1500); return }
    this.film.close()
    this.root.classList.remove('w-filming')
  }
  watch() {
    const { filming, clock } = this, { scene, slide } = filming, time = this.film.time, length = scene.to - scene.from
    if (!filming.isOn) { if (clock > 14000) this.filmFailed(); return 0 }
    const parts = scene.say ? show.halves(scene.say) : []
    if (scene.spoken == null ? time > scene.from + 0.6 : time >= scene.spoken - 0.1) {
      if (!filming.spokeAt) filming.spokeAt = clock
      const gap = 260 + 1000 * Math.min(2.2, parts[0].length / 17)
      parts.forEach((_, i) => { if (slide.spokenParts <= i && clock - filming.spokeAt >= i * gap) { slide.spokenParts = i + 1; slide.speak(i) } })
    }
    // Words that were only just said get read, too.
    if (time >= scene.to || clock > (length + 16) * 1000) this.current.end = clock
    return (time - scene.from) / length
  }

  // MARK: Drawing

  /** Makes a slide without showing it. */
  compose(slide, isStill) {
    const story = this, { W, H, tall, pad, stage } = this, el = h('div', `w-slide${isStill ? ' w-still' : ''}${slide.isScene ? ' w-has-hole' : ''}`), content = h('div', 'w-content'), fits = []
    // Nothing can be measured before the slide is on the page.
    const fitted = (run) => { if (el.parentNode) run(); else fits.push(run) }
    el.appendChild(content)
    const stageOf = {
      W, H, tall, pad, el: content, slide, isStill, sound: this.sound, isTV: this.host.isTV, isCalm: this.root.classList.contains('w-calm'), roll: dice(slide.seed || (slide.seed = Math.floor(this.roll() * 1e9) + 1)), pulses: [], events: [], steps: [],
      /** Runs something at a moment of the slide. A slide that's drawn anew has had its sounds already, but not what it can't go on without. */
      on(ms, run, isNeeded) { if (!isStill || isNeeded) this.events.push([ms, run]) },
      /** Runs with the time in ms on each frame until it says it's done. */
      each(run) { this.steps.push(run) },
      pulse(one, amount) { this.pulses.push([one, amount]) },
      fit(one, w, height, least) { fitted(() => fit(one, w, height, least)) },
      fitLine(one, w, then, least = 20) { fitted(() => { one.style.whiteSpace = 'nowrap'; one.style.display = 'inline-block'; let size = parseFloat(one.style.fontSize); while (one.offsetWidth > w && size > least) one.style.fontSize = `${size *= 0.94}px`; then() }) },
      /** Puts something on the slide: `move` is how it comes, `turn` how crooked it is, and `beat` how much it jumps with the song. */
      add(one, { x, y, w, h: height, move, delay = 0, turn, beat, boil, origin, fit: most }) {
        let inner = one
        if (turn || boil) { inner = h('div', boil ? 'w-boil' : '', inner); if (turn) { const tilt = h('div', '', inner); tilt.style.transform = `rotate(${turn.toFixed(2)}deg)`; inner = tilt } }
        if (beat) { inner = h('div', 'w-beating', inner); this.pulses.push([inner, beat]); if (origin) inner.style.transformOrigin = origin }
        const box = at(h('div', move ? `w-in w-${move}` : '', inner), x, y, w, height)
        if (move) { box.style.animationDelay = `${Math.round(delay)}ms`; if (origin) box.style.transformOrigin = origin }
        content.appendChild(box)
        if (most) this.fit(one, w, most)
        return box
      },
      choose(list) { if (story.current !== slide) return; stage.choices = list; stage.focused = null; for (const one of list) one.el.onclick = one.run; if (list.length && story.host.isTV) story.focus(list[0]) },
      finish: (ms) => story.finish(ms),
      picture: (item, kind, w, height) => story.picture(item, kind, w, height),
      poster(item, w, sharpness) { return story.poster(item, w, this.roll, sharpness) },
      portrait: (person, w) => { const image = story.image(`/Items/${person.id}/Images/Primary`, { tag: person.image, maxWidth: story.pixels(w) }); image.style.width = image.style.height = `${w}px`; image.style.objectPosition = '50% 18%'; return image },
      sheet(svg) { svg.setAttribute('class', `w-paper w-sheet ${isStill ? '' : 'w-from-' + story.sheet}`); el.insertBefore(svg, content) },
    }
    if (!slide.isScene) {
      // A sheet with a torn edge on every side, larger than the screen.
      const roll = stageOf.roll, over = 60 + Math.max(pad.t, pad.r, pad.b, pad.l), points = [], corner = [[-over, -over], [W + over, -over], [W + over, H + over], [-over, H + over]]
      corner.forEach(([x, y], i) => { const [nx, ny] = corner[(i + 1) % 4]; for (let k = 0; k < 5; k++) points.push([x + (nx - x) * k / 5 + roll.between(-34, 34), y + (ny - y) * k / 5 + roll.between(-34, 34)]) })
      stageOf.sheet(drawing(W, H, [[points, slide.color]]))
    }
    slide.draw(stageOf)
    return { el, stageOf, fits }
  }
  draw(slide, isStill) {
    this.stage.choices = null
    const { el, stageOf, fits } = this.compose(slide, isStill)
    if (isStill && this.layer) this.layer.remove()
    this.layer = el
    this.stageOf = stageOf
    this.stage.appendChild(el)
    fits.forEach((run) => run())
    if (isStill && slide.isScene) { this.placeFilm(slide); if (this.filming && this.filming.isOn) slide.shutter.classList.add('w-open') }
  }
  pixels(w) { const wanted = w * this.u * Math.min(2, window.devicePixelRatio || 1); return [120, 200, 300, 400, 600, 900, 1300, 1920].find((x) => x >= wanted * 0.92) || 1920 }
  image(path, query) { const el = new Image(); el.decoding = 'async'; el.alt = ''; el.draggable = false; el.src = this.host.picture(path, { ...query, quality: 88 }); el.onerror = () => el.classList.add('w-lost'); return el }
  picture(item, kind, w, height) {
    const isEpisode = item.Type === 'Episode' && !show.hasBackdrop(item), back = isEpisode && item.ParentBackdropImageTags && item.ParentBackdropImageTags[0], id = back ? item.ParentBackdropItemId : item.Id, tag = back || (kind === 'Backdrop' ? (item.BackdropImageTags || [])[0] : (item.ImageTags || {}).Primary)
    const el = this.image(back || kind === 'Backdrop' ? `/Items/${id}/Images/Backdrop/0` : `/Items/${id}/Images/Primary`, { tag, maxWidth: this.pixels(Math.max(w, height * 1.5)) })
    el.style.width = `${w}px`
    el.style.height = `${height}px`
    return el
  }
  posterOf(item, w) { return [`/Items/${item.Id}/Images/Primary`, { tag: (item.ImageTags || {}).Primary, maxWidth: this.pixels(w) }] }
  poster(item, w, roll, sharpness = 1) {
    const el = this.image(...this.posterOf(item, w * sharpness))
    el.className = 'w-poster'
    el.style.width = `${w}px`
    el.style.height = `${w * 1.5}px`
    const box = h('div', 'w-poster-box', el)
    // The name does for a poster that can't be had.
    el.onerror = () => { const name = cutout(item.Name || '', w * 0.2, roll || dice(7), { color: WHITE, step: 0, move: 'plain' }); name.style.padding = `${w * 0.08}px`; box.style.background = BLUE; box.textContent = ''; box.appendChild(name); fit(name, w, w * 1.5, 10) }
    box.style.width = `${w}px`
    box.style.height = `${w * 1.5}px`
    return box
  }
  print(canvas) { return printPoster(canvas, this.data, this) }
  async save(canvas) {
    try {
      await this.printing
      const blob = await new Promise((resolve, reject) => canvas.toBlob((made) => (made ? resolve(made) : reject(new Error('empty'))), 'image/png'))
      await this.host.save(blob, `${this.host.name || 'Bloom'} ${this.data.year}.png`)
    } catch (e) { /* They changed their mind, or the picture can't be read. */ }
  }

  frame(now) {
    if (this.isGone) return
    requestAnimationFrame(this.frame)
    const passed = Math.min(100, now - (this.last || now)), { current, stageOf } = this
    this.last = now
    if (!current || !stageOf || this.isPaused) return
    this.clock += passed
    const { clock } = this
    stageOf.events = stageOf.events.filter(([ms, run]) => { if (ms > clock) return true; run(); return false })
    if (this.current !== current) return
    stageOf.steps = stageOf.steps.filter((run) => !run(clock))
    // Everything jumps a little with the song.
    const { beat } = this.sound
    if (beat !== this.beat) { this.beat = beat; for (const [el, amount] of stageOf.pulses) el.style.transform = `scale(${(1 + amount * beat).toFixed(4)})` }
    let part = current.waits ? 0 : clock / (current.end || current.ms)
    if (this.filming) { part = this.watch(); if (this.current !== current) return }
    const fill = this.fills && this.fills[this.at]
    if (fill) fill.style.transform = `scaleX(${Math.max(0, Math.min(1, current.waits ? 1 : part)).toFixed(4)})`
    if (!current.waits && clock >= (current.end == null ? current.ms : current.end)) { if (current.isQuestion && !current.answer) return; this.go(this.at + 1) }
  }

  destroy() {
    if (this.isGone) return
    this.stopFilm()
    this.isGone = true
    this.turn++
    for (const stop of this.stops) stop()
    clearTimeout(this.telling)
    clearTimeout(this.sizing)
    clearTimeout(this.fetching)
    clearTimeout(this.looking)
    this.sound.close()
  }
}
export { clip, INK, strip }
