// The player: the video, what's drawn over it, and what the remote does while it's on.
import { arrive, depart, move } from './motion.js'
import { app, changed, close as closePage, open as openPage, serverName, top, trouble } from './app.js'
import * as art from './art.js'
import { TICKS } from './api.js'
import { unhide } from './remembered.js'
import { prefs, ratesIncluding, setPref, step, usual, usualRate } from './preferences.js'
import { subtitlePlace, subtitleStyle } from './look.js'
import { stopTheme } from './theme.js'
import * as text from './text.js'
import { Buttons, button, h, icon, Message, picture, put } from './ui.js'
import { ElementEngine, isStarting, isTV, PlaneEngine } from './engines.js'
import { carryOn, isPGS, isText, makeSession, neighbours, pick, pickedFor, report, startOf } from './session.js'
import { readAhead, Subtitles } from './subtitles.js'
import { Behind } from './title.js'

// Getting ready: the server's answer for titles that may be played next, and one of them opened up to its first picture.

const answers = new Map()
let warm = null
const MATTERS = ['maxHeight', 'hdr', 'audioChannels', 'resumeRewind', 'burnInSubtitles', 'SubtitleMode', 'SubtitleLanguagePreference', 'AudioLanguagePreference', 'PlayDefaultAudioTrack', 'RememberAudioSelections', 'RememberSubtitleSelections']
const keyOf = (item) => JSON.stringify([app.account.user, item.Id, pickedFor(item), usualRate(), MATTERS.map((name) => prefs[name])])

function answerFor(item) {
  const key = keyOf(item), known = answers.get(key)
  if (known && Date.now() - known.at < 240000) return known.answer
  const answer = makeSession(item)
  answers.set(key, { answer, at: Date.now() })
  answer.catch(() => answers.delete(key))
  if (answers.size > 12) answers.delete(answers.keys().next().value)
  return answer
}

/** Gets ready to play something. With `opens` the video is opened too, which one title at a time can have. `isQuiet` leaves out HDR, for which some TVs change the whole picture. */
export function ready(item, opens, isQuiet) {
  if (!item || !app.client || app.player || item.Type === 'TvChannel' || isStarting()) return
  const key = keyOf(item), start = startOf(item), answer = answerFor(item).catch(() => null)
  if (!opens || (warm && warm.key === key && warm.start === start)) return
  drop()
  const mine = warm = { key, start, engine: null, session: null, words: null }
  answer.then(async (session) => {
    // Something the server has to change would keep it busy for nothing.
    if (warm !== mine || !session || !session.isDirect || (isQuiet && !/^SDR$/.test((session.video || {}).VideoRangeType))) return
    // Opening holds up the TV for a fifth of a second, which shows while something moves. A page and its picture take most of one to come in.
    await still(900)
    if (warm !== mine) return
    mine.session = session
    // Its subtitles come over the same line, so the video goes first.
    mine.engine = makeEngine({ ready() { if (warm === mine) mine.words = readAhead(session, start) }, playing() {}, waiting() {}, ended() {}, failed() { if (warm === mine) drop() } })
    mine.engine.open(session.url, { start, is4K: session.is4K })
  })
}
/** Waits until no button has been pressed for a while. */
export async function still(ms) { for (let left; (left = app.pressedAt + ms - Date.now()) > 0;) await new Promise((resolve) => setTimeout(resolve, left)) }

let leaving = null
/** Lets go of what was opened ahead. That holds up the TV for a quarter of a second, so it waits until nobody is likely to press anything. The next one to be opened takes its place anyway. */
export function drop(isAtOnce) {
  const old = warm
  warm = null
  if (old && old.words) old.words.close()
  if (old && old.engine) {
    leave()
    const { engine } = old
    leaving = engine
    engine.on = { ready() {}, playing() {}, waiting() {}, ended() {}, failed() {} }
    if (!isAtOnce) still(4000).then(() => { if (leaving === engine) leave() })
  }
  if (isAtOnce) leave()
}
function leave() { const engine = leaving; leaving = null; if (engine) engine.close() }
// There's only one player in a TV, so what's left of the last film goes first.
const makeEngine = (on) => { leave(); return isTV() ? new PlaneEngine(on) : new ElementEngine(on) }

/** How many episodes have come by themselves since anyone pressed a button. */
let autoplayed = 0
/** Whoever uses the remote, or another device in its place, is still watching. */
export const someoneIsThere = () => { autoplayed = 0 }
/** `options` can have `from` in seconds, `queue`, the parts that follow, and `trailers`, how many of what's left are only there before a film. */
export function play(item, options = {}) {
  if (!item || !app.client) return
  if (!options.isAutomatic) autoplayed = 0
  if (isStarting()) { window.onload = () => play(item, options); return }
  if (!options.group && app.sync && app.sync.isActive) return app.sync.offer(item, options.from == null ? startOf(item) : options.from, options.queue)
  const last = app.player, page = top()
  if (last) last.leave(true)
  if (page && page.covered) page.covered()
  app.player = new Player(item, options, !!last)
}

const SKIPS = { Intro: 'Skip intro', Recap: 'Skip recap', Outro: 'Skip credits', Commercial: 'Skip ad', Preview: 'Skip preview' }

export class Player {
  constructor(item, options, isNext) {
    Object.assign(this, { isNext, item, full: item, queue: options.queue || [], segments: [], passed: [], before: null, after: null, focus: null, delay: 0, isLive: item.Type === 'TvChannel' })
    this.group = options.group
    this.trailers = options.trailers || 0
    this.wantsTrailers = prefs.cinemaMode && item.Type === 'Movie' && !this.group && options.trailers == null && (options.from == null ? startOf(item) : options.from) === 0
    this.isPaused = !!this.group
    stopTheme(true)
    this.build()
    this.start(options)
    this.timer = setInterval(() => this.tick(), 200)
  }

  drawLook() {
    this.subs.style.bottom = `${subtitlePlace()}px`
    this.words.style.cssText = subtitleStyle()
    // The time takes more room when it says how long all of it is.
    this.width = Math.round(1672 - (prefs.showsRemainingTime ? 158 : 288) * Math.max(1, prefs.textSize / 100))
    this.bar.style.width = `${this.width}px`
    this.drawTime()
  }
  preferencesChanged() { this.drawLook(); if (this.choice === 'Size') this.sized() }

  build() {
    this.cover = h('div', 'cover', new Behind(this.item, true).el)
    this.pgs = h('canvas', 'pgs')
    this.pgs.width = 1920; this.pgs.height = 1080
    this.words = h('p')
    this.subs = h('div', 'subs', this.words)
    this.state = h('span', 'icon state')
    this.done = h('i')
    this.knob = h('em')
    this.bar = h('div', 'bar2', h('div', 'fill', this.done), this.knob)
    this.rest = h('div', 'left')
    this.ends = h('div', 'ends')
    this.peek = h('div', 'peek')
    this.what = h('div', 'what')
    this.what.addEventListener('click', () => { if (this.isShown) this.leave() })
    this.together = h('div', 'together')
    this.options = new Buttons([])
    this.hud = h('div', 'hud', h('div', 'shade'), this.what, this.ends, this.together, this.state, this.bar, this.rest, this.peek, this.options.el)
    this.prompt = h('div', 'prompt')
    this.wait = h('div', 'wait')
    this.el = h('div', '', this.cover, this.pgs, this.subs, h('div', 'low'), this.hud, this.prompt, this.wait)
    this.el.id = 'player'
    this.subtitles = new Subtitles(this.words, this.pgs)
    this.drawLook()
    document.body.appendChild(this.el)
    arrive(this.el, 200)
    // The page stays under it until it's there. After another film there's none to see.
    this.entered = this.isNext || !this.el.animate ? Promise.resolve() : new Promise((resolve) => setTimeout(resolve, 200))
    if (this.isNext || !this.el.animate) document.documentElement.classList.add('plays')
    else this.entered.then(() => { if (!this.isGone) document.documentElement.classList.add('plays') })
    this.drawName()
    this.drawGroup()
    this.drawState()
  }

  // Opening

  /** Opens the title, or opens it again with other tracks or at another quality. */
  async start(options) {
    const round = this.round = {}, isMine = () => this.round === round && !this.isGone
    this.wants = this.group ? !!this.group.playing && !this.isPaused : true
    this.isOpening = true
    this.isMoving = true
    this.setWaiting(true)
    this.time = options.from != null ? options.from : this.isLive ? 0 : startOf(this.item)
    try {
      if (this.wantsTrailers) {
        this.wantsTrailers = false
        const list = await app.client.intros(this.item.Id).catch(() => [])
        if (!isMine()) return
        if (list.length) return play(list[0], { from: 0, queue: list.slice(1).concat(this.item, this.queue), trailers: list.length })
      }
      const isPlain = !Object.keys(options).some((x) => !['from', 'queue', 'trailers', 'isAutomatic'].includes(x)), key = keyOf(this.item)
      let engine = null, words = null
      if (isPlain && warm && warm.key === key && warm.engine && warm.engine.state !== 'failed') { ({ engine, words } = warm); this.session = warm.session; warm = null } else drop()
      const session = engine ? this.session : isPlain && !this.isLive ? await answerFor(this.item) : await makeSession(this.item, options)
      answers.delete(key)
      if (!isMine()) { if (engine) engine.close(); return }
      session.start = this.time
      this.session = session
      if (!this.isLearned) { this.isLearned = true; this.full = session.full; this.drawName(); this.drawBar(); this.learn() }
      const on = {
        ready: () => { if (isMine()) this.prepared(round) },
        playing: () => { if (isMine()) this.began() },
        waiting: (is) => { if (isMine()) this.setWaiting(is) },
        ended: () => { if (isMine()) this.ended() },
        failed: () => { if (isMine()) this.failed() },
      }
      if (engine) {
        this.engine = engine
        engine.on = on
        if (engine.state === 'ready') this.prepared(round)
        if (!isMine()) return
        if (Math.abs(engine.last - this.time) > 2) engine.seek(this.time)
      } else {
        this.engine = makeEngine(on)
        this.engine.open(session.url, { start: this.time, is4K: session.is4K })
      }
      if (this.isMine(round) && this.wants) this.engine.play()
      this.subtitles.delay = this.delay
      if (!session.isBurnedIn) this.useSubtitle(session.subtitle, words)
      this.drawOptions()
      this.drawTime()
    } catch (error) {
      if (!isMine()) return
      if (options.isDrawn) this.again({ subtitle: -1 }); else if (this.trailers && error.status !== 0) this.next(); else this.giveUp(error.status === 0 ? `${serverName()} isn’t answering` : error.message)
    }
  }
  isMine(round) { return this.round === round && !this.isGone }

  prepared(round) {
    this.tune()
    if (!this.isMine(round) || !this.group) return
    this.isOpening = false
    this.setWaiting(false)
    if (!this.wants) { this.isPaused = true; this.show('time') }
    this.group.check()
  }
  prepareGroup(start) {
    this.applyPlay(false)
    if (!this.isLive && Math.abs(this.now - start) > 0.01) this.applySeek(start)
  }
  detachGroup() {
    this.group = null
    this.drawGroup()
    this.drawOptions()
    this.drawState()
  }
  drawGroup() {
    const group = this.group
    this.together.textContent = group ? group.error || (group.isWaiting ? 'Waiting for everyone' : group.groupName + ' · ' + group.participants.length) : ''
  }

  /** The right sound, once the file is open. A file the TV can't switch in is sent by the server with that sound only. */
  tune() {
    const { session } = this, inside = session.audios.filter((x) => !x.IsExternal), place = session.audio ? inside.indexOf(session.audio) : 0
    if (!session.isDirect || inside.length < 2) return
    if (place < 0 || !this.engine.pickAudio(place, inside)) this.again({ audio: session.audio.Index, tries: 1 })
  }
  /** Opens the same title again where it is, with something different about it. */
  again(change) {
    const { session } = this, from = this.isLive ? 0 : this.now
    this.close()
    this.start(Object.assign({ from, source: session.source.Id, audio: session.audio ? session.audio.Index : undefined, subtitle: session.subtitle ? session.subtitle.Index : -1, bitrate: session.bitrate, tries: session.tries, isDrawn: session.isDrawn && change.subtitle == null }, change))
  }
  /** Lets go of the video, and tells the server. */
  close() {
    if (this.engine) { this.time = this.isOver ? this.length : this.now; this.engine.close(); this.engine = null }
    this.subtitles.stop()
    if (!this.isReported) return Promise.resolve()
    this.isReported = false
    const told = report(this.session, 'stop', { time: this.time, isPaused: false })
    // The server takes a while over this, and forgets what has begun since.
    told.then(() => { if (app.player) app.player.tell() }, () => {})
    return told
  }

  began() {
    this.isOpening = false
    this.setWaiting(false)
    this.isPaused = false
    this.entered.then(() => this.cover.classList.add('gone'))
    keepAwake(true)
    this.drawState()
    this.drawTime()
    if (!this.isReported) { this.isReported = true; this.reportedAt = Date.now(); report(this.session, 'start', { time: this.now, isPaused: false }); unhide(this.session.item) }
    if (this.isLive && !this.wasShown) { this.wasShown = true; this.show('time') }
  }
  failed() {
    const { session } = this
    // The server can't draw the subtitle either, so the film goes on without it.
    if (session.isDrawn) return this.again({ subtitle: -1 })
    if (session.tries < 2) return this.again({ tries: session.tries + 1 })
    if (this.trailers) return this.next()
    this.giveUp(`${this.item.Name} can’t be played on this TV`)
  }
  giveUp(words) {
    const { item, now, group } = this, id = group && group.id
    this.leave()
    const retry = () => {
      closePage()
      if (group && app.sync !== group) return
      if (!app.sync || !app.sync.isActive) return play(item, now > 1 ? { from: now } : {})
      // A retry on this TV should follow the group to its current film and position.
      if (group && group.id === id && group.canRejoin) group.rejoin().catch((error) => {
        if (group.id === id && group.canRejoin) group.warn((error && error.message) || 'Couldn’t reach the group.')
      })
    }
    openPage(trouble(words, [button('Try again', retry), button('Back', closePage)]))
  }

  /** What the player can do without while it opens: intros and what comes after. */
  async learn() {
    const { item, isLive } = this, quiet = (p, none) => p.catch(() => none)
    const [segments, around] = await Promise.all([
      !isLive && ['Episode', 'Movie'].includes(item.Type) ? quiet(app.client.segments(item.Id), []) : [], quiet(neighbours(item), { before: null, after: null }),
    ])
    if (this.isGone) return
    this.segments = segments
    this.before = around.before
    this.after = this.queue[0] || around.after
    if (!this.queue.length && this.full.PartCount > 1) {
      const parts = await quiet(app.client.get(`/Videos/${item.Id}/AdditionalParts`, { userId: app.client.user }).then((x) => x.Items), [])
      if (this.isGone) return
      if (parts.length) { this.queue = parts; this.after = parts[0] }
    }
    this.drawOptions()
  }

  // Time

  get now() { return this.engine ? this.engine.time : this.time || 0 }
  get length() { return this.isLive ? 0 : (this.session && this.session.length) || (this.engine && this.engine.length) || text.seconds(this.item) }
  get chapters() { return (this.full.Chapters || []).map((x) => ({ start: x.StartPositionTicks / TICKS, name: x.Name })) }

  tick() {
    if (!this.engine || this.isGone) return
    this.wait.classList.toggle('on', !!this.waitsSince && Date.now() - this.waitsSince > 450)
    const { now } = this
    if (!this.isOpening) this.subtitles.at(now)
    if (this.isShown) {
      this.drawTime()
      if (!this.isPaused && this.aim == null && Date.now() - this.usedAt > prefs.controlsSeconds * 1000) this.hide()
    }
    if (this.isReported && Date.now() - this.reportedAt > 10000) this.tell()
    if (!this.isOpening && this.aim == null) this.ask(now)
  }
  tell() { if (!this.isReported) return; this.reportedAt = Date.now(); report(this.session, 'progress', { time: this.now, isPaused: !!this.isPaused }) }
  setWaiting(is) {
    this.waitsSince = is ? this.waitsSince || Date.now() : 0
    if (!is) this.wait.classList.remove('on')
    if (this.group) this.group.check()
  }

  seek(to) {
    if (this.isLive || !this.engine) return
    const target = Math.max(0, Math.min(to, Math.max(0, this.length - 1)))
    if (this.group) return this.group.seek(target)
    this.applySeek(target)
  }
  applySeek(to) {
    if (!this.engine || this.isLive) return
    this.engine.seek(to)
    this.passed = this.passed.filter((x) => x.end >= to)
    this.drawTime()
    this.tellSoon(1500)
  }
  /** Several changes in a row are told once. */
  tellSoon(wait = 300) { clearTimeout(this.tellTimer); this.tellTimer = setTimeout(() => this.tell(), wait) }
  /** Left and right move a mark first. The video follows once the presses stop, and faster steps come with holding. */
  scrub(way, times) {
    if (this.isLive || !this.length) return
    const first = way < 0 ? prefs.skipBack : prefs.skipForward, by = times < 6 ? first : times < 18 ? Math.max(30, first) : Math.max(60, this.length / 60)
    this.aim = Math.max(0, Math.min(this.length - 5, (this.aim == null ? this.now : this.aim) + way * by))
    this.show('time')
    this.drawTime()
    this.drawPeek(this.aim)
    clearTimeout(this.aimTimer)
    this.aimTimer = setTimeout(() => this.land(), 450)
  }
  land() {
    clearTimeout(this.aimTimer)
    if (this.aim == null) return
    const to = this.aim
    this.aim = null
    this.seek(to)
    this.peekTimer = setTimeout(() => this.peek.classList.remove('on'), 900)
  }

  get offersPlay() { return this.isPaused && !(this.group && this.group.starting) }
  toggle(wanted = !!this.offersPlay) {
    if (!this.engine || this.isOpening || wanted === !this.offersPlay) return
    if (this.group) return this.group.request(wanted)
    this.applyPlay(wanted)
  }
  applyPlay(wanted) {
    this.wants = wanted
    if (!this.engine || wanted === !this.isPaused) return
    this.isPaused = !wanted
    if (wanted) this.engine.play(); else this.engine.pause()
    keepAwake(wanted)
    this.drawState()
    this.tell()
  }

  // What's asked over the video

  ask(now) {
    const here = this.segments.filter((x) => SKIPS[x.type] && now >= x.start && now < x.end - 1), left = this.length - now, action = (x) => prefs[`segmentActions.${x.type}`]
    const passing = !this.group && here.find((x) => action(x) === 'skip' && !this.passed.includes(x))
    if (passing) return this.pass(passing, true)
    // A group moves together, so there it's only offered.
    const segment = here.find((x) => (action(x) === 'ask' || (this.group && action(x) === 'skip')) && !this.passed.includes(x))
    const credits = this.segments.filter((x) => x.type === 'Outro').pop()
    const isNearEnd = left > 0 && (credits ? now >= credits.start : left <= (this.length > 2400 ? 40 : 30))
    let kind = segment || null
    if (!this.group && this.after && !this.isLive && !this.trailers && prefs.playNext && this.length > 300 && isNearEnd && !this.passed.includes('next')) kind = 'next'
    if (kind !== this.asked) this.showPrompt(kind, segment)
    if (kind === 'next') this.when.textContent = left < 60 ? `Next episode in ${Math.ceil(left)}` : 'Next episode'
  }
  /** Goes to what comes after a part. Credits that nothing follows are the end, as far as the next episode goes. */
  pass(segment, isAutomatic) {
    this.passed.push(segment)
    if (segment.type !== 'Outro' || segment.end < this.length - 5 || !this.after) return this.seek(segment.end)
    if (!isAutomatic) return this.next()
    this.isOver = true
    this.engine.pause()
    return this.ended()
  }
  showPrompt(kind, segment) {
    this.asked = kind
    // The one that was there fades out while the next one comes.
    const last = this.prompt
    this.prompt = h('div', 'prompt')
    this.el.insertBefore(this.prompt, last)
    depart(last)
    arrive(this.prompt)
    this.promptButtons = null
    this.el.classList.toggle('asks', kind === 'next')
    if (!kind) { if (this.focus === 'prompt') { this.focus = null; if (this.isShown) this.setFocus('time') } return }
    // Whoever wants to see the credits doesn't want to be asked about them again.
    const pass = () => { this.passed.push(kind, ...this.segments.filter((x) => x.type === 'Outro')); this.showPrompt(null) }
    if (kind === 'next') {
      const { after } = this
      this.promptButtons = new Buttons([button('Watch credits', pass), { el: h('div', 'button', icon('play'), 'Play'), run: () => this.next() }])
      this.promptButtons.at = 1
      this.when = h('p', 'when')
      add(this.prompt, h('div', '', h('h2', '', after.IndexNumber == null || after.Type !== 'Episode' ? after.Name : `${after.IndexNumber}. ${after.Name}`), this.when, this.promptButtons.el), picture(art.wide(after, 440), 440))
      app.player = null; ready(after, false); app.player = this
    } else {
      this.promptButtons = new Buttons([button(SKIPS[segment.type], () => { this.showPrompt(null); this.pass(segment) })])
      add(this.prompt, this.promptButtons.el)
    }
    if (!this.isShown) this.setFocus('prompt')
  }

  /** Another device adds to what comes after this. What was asked for goes on after its trailers. */
  enqueue(items, isNext) {
    const at = isNext ? this.trailers : this.queue.length
    this.queue = this.queue.slice(0, at).concat(items, this.queue.slice(at))
    this.after = this.queue[0]
    if (this.asked === 'next') this.showPrompt(null)
    this.drawOptions()
  }
  next(isAutomatic) {
    if (this.group) return this.group.move(true)
    const { after, queue, trailers } = this
    if (!after) return this.leave()
    if (queue.length && !trailers) carryOn(this.item, after)
    return play(after, Object.assign({ queue: queue.slice(1), from: queue.length ? 0 : undefined, isAutomatic }, trailers ? { trailers: trailers - 1 } : {}))
  }
  previous() { if (this.group) return this.group.move(false); if (this.now > 8 && !this.isLive) this.seek(0); else if (this.before) play(this.before) }
  ended() {
    this.time = this.length
    if (this.group) {
      // The server may already have advanced while the next title is being fetched.
      if (!this.group.loading && this.group.player === this) this.next()
      return
    }
    const { after, queue } = this, isEpisode = !!after && after.Type === 'Episode'
    if (!after || this.isLive || (!prefs.playNext && (isEpisode || !queue.length))) return this.leave()
    if (queue.length && !isEpisode) return this.next(true)
    autoplayed++
    if (prefs.stillWatchingAfter && autoplayed >= prefs.stillWatchingAfter) return this.askIfWatching()
    return this.next(true)
  }
  askIfWatching() {
    const { after, queue } = this
    this.leave()
    openPage(new Message('Still watching?', [{ el: h('div', 'button', icon('play'), 'Keep watching'), run: () => { closePage(); play(after, { queue: queue.slice(1), from: queue.length ? 0 : undefined }) } }, button('Stop', closePage)]))
  }

  // What the remote does

  /** `times` counts up while a key is held. */
  key(key, times = 0) {
    this.usedAt = Date.now()
    someoneIsThere()
    switch (key) {
      case 'playpause': this.toggle(); return this.isPaused ? this.show('time') : undefined
      case 'play': return this.toggle(true)
      case 'pause': this.toggle(false); return this.show('time')
      case 'stop': return this.leave()
      case 'forward': return this.scrub(1, times + 6)
      case 'rewind': return this.scrub(-1, times + 6)
      case 'next': return this.group || this.after ? this.next() : undefined
      case 'previous': return this.previous()
      case 'channelup': return this.isLive && this.after ? play(this.after) : undefined
      case 'channeldown': return this.isLive && this.before ? play(this.before) : undefined
      case 'back': return this.back()
    }
    if (this.focus === 'prompt') {
      const isRow = this.promptButtons.list.length > 1
      if (key === 'ok' || (isRow && (key === 'left' || key === 'right'))) return this.promptButtons.key(key)
      if (key === 'up' || key === 'down') return this.show('time')
    }
    if (this.focus === 'options') {
      if (key === 'up') { this.openChoice(null); return this.setFocus('time') }
      return key === 'down' ? undefined : this.options.key(key)
    }
    // The timeline has focus, or nothing does.
    if (key === 'left' || key === 'right') return this.isLive ? this.show('time') : this.scrub(key === 'left' ? -1 : 1, times)
    if (key === 'ok' || key === 'hold') {
      if (this.aim != null) return this.land()
      if (times) return undefined
      if (this.isLive) return this.isShown ? this.hide() : this.show('time')
      this.toggle()
      return this.isPaused ? this.show('time') : undefined
    }
    if (!this.isShown) return this.show('time')
    if (key === 'down' && this.options.isReady) return this.setFocus('options')
    if (key === 'up') return this.promptButtons ? this.setFocus('prompt') : this.hide()
    return undefined
  }
  back() {
    if (this.aim != null) { clearTimeout(this.aimTimer); this.aim = null; this.peek.classList.remove('on'); return this.drawTime() }
    if (this.choice) return this.openChoice(this.choice === 'Size' || this.choice === 'Timing' ? 'Subtitles' : null)
    if (this.isShown) return this.hide()
    if (this.focus === 'prompt') { this.passed.push(this.asked); if (this.asked === 'next') this.passed.push(...this.segments.filter((x) => x.type === 'Outro')); return this.showPrompt(null) }
    return this.leave()
  }

  show(focus) {
    this.usedAt = Date.now()
    if (!this.isShown) { this.isShown = true; this.el.classList.add('live'); this.drawTime() }
    if (this.focus !== focus) this.setFocus(focus)
  }
  hide() {
    this.isShown = false
    this.el.classList.remove('live')
    this.peek.classList.remove('on')
    this.setFocus(this.promptButtons ? 'prompt' : null)
    if (this.choice) this.openChoice(null)
  }
  setFocus(focus) {
    this.focus = focus
    this.hud.classList.toggle('time', focus === 'time')
    if (focus === 'options') this.options.focus(this.options.list[this.options.at] ? undefined : 0); else this.options.blur()
    if (this.promptButtons) { if (focus === 'prompt') this.promptButtons.focus(); else this.promptButtons.blur() }
  }

  /** Stops, and goes back to the page behind. */
  leave(isReplaced) {
    if (this.isGone) return
    if (this.group && !isReplaced) this.group.stepAway()
    const { item } = this, length = this.length
    const told = this.close()
    this.isGone = true
    clearInterval(this.timer); clearTimeout(this.aimTimer); clearTimeout(this.tellTimer); clearTimeout(this.peekTimer)
    keepAwake(false)
    depart(this.el)
    if (app.player === this) app.player = null
    if (!isReplaced && document.documentElement.classList.contains('plays')) {
      document.documentElement.classList.remove('plays')
      top().reveal(true)
      arrive(document.getElementById('pages'), 260)
    }
    // The page shows the new place at once. The server says so too when it has heard.
    if (length && !this.isLive) {
      const share = this.time / length
      item.UserData = Object.assign({}, item.UserData, share > 0.9 ? { Played: true, PlaybackPositionTicks: 0 } : { PlaybackPositionTicks: share > 0.05 ? Math.round(this.time * TICKS) : 0 })
    }
    const refresh = () => { changed(); const page = top(); if (!app.player && page && page.shown) page.shown(false) }
    told.then(refresh, refresh)
  }
  /** Another app comes up, or Bloom does again. */
  sleep() {
    if (!this.engine) return
    // It stands still until it's back, or for good when the TV is switched off.
    if (this.isReported) report(this.session, 'progress', { time: this.now, isPaused: true })
    this.engine.sleep()
  }
  wake() { if (this.engine) { this.engine.wake(); this.tellSoon() } }

  // Tracks and the rest of the options

  /** `words` is what was read of it ahead. */
  useSubtitle(stream, words) {
    this.subtitles.use(this.session, stream, () => {
      if (this.isGone || this.session.subtitle !== stream) return
      // The server can still draw it into the video, if it's one that was asked for.
      if (this.isChosen && !this.session.isBurnedIn) this.again({ subtitle: stream.Index, isDrawn: true })
      else { this.session.subtitle = null; this.drawOptions() }
    }, words, this.now)
  }
  pickSubtitle(stream) {
    const { session } = this
    pick(this.item, { subtitle: stream, isOff: !stream })
    this.isChosen = true
    if (session.isBurnedIn || (stream && ((!isText(stream) && !isPGS(stream)) || (prefs.burnInSubtitles && !session.isDirect)))) { this.again({ subtitle: stream ? stream.Index : -1 }); return }
    session.subtitle = stream
    this.useSubtitle(stream)
    this.tell()
  }
  pickAudio(stream) {
    const { session } = this, inside = session.audios.filter((x) => !x.IsExternal)
    pick(this.item, { audio: stream })
    if (session.isDirect && inside.includes(stream) && this.engine.pickAudio(inside.indexOf(stream), inside)) { session.audio = stream; this.tell(); return }
    this.again({ audio: stream.Index, tries: session.isDirect ? 1 : session.tries })
  }

  drawOptions() { this.openChoice(this.choice, true) }
  /** The line of options, or the choices of one of them in its place. */
  openChoice(name, isQuiet) {
    const { session } = this
    const from = this.choice
    this.choice = name
    this.el.classList.toggle('chooses', !!name)
    const more = (title) => ({ el: h('div', 'button', title, icon('next')), run: () => this.openChoice(title) })
    let list = []
    if (!name) {
      if (session && session.subtitles.length) list.push(this.choiceButton('Subtitles'))
      if (session && session.audios.length > 1) list.push(this.choiceButton('Audio'))
      if (this.chapters.length > 1) list.push(this.choiceButton('Chapters'))
      if (session && !this.isLive) list.push(this.choiceButton('Quality'))
      if (this.group) {
        const info = this.group.info
        if (info && info.PlayingItemIndex > 0) list.push(button('Previous', () => this.previous()))
        if (info && info.PlayingItemIndex + 1 < info.Playlist.length) list.push(button('Next', () => this.next()))
        list.push(button('Leave group', () => this.group.leave()))
      } else if (this.isLive) { if (this.before) list.push(button('Previous channel', () => play(this.before))); if (this.after) list.push(button('Next channel', () => play(this.after))) } else if (this.after) list.push(button(this.trailers > 1 ? 'Next trailer' : this.trailers ? 'Skip to the movie' : this.after.Type === 'Episode' ? 'Next episode' : 'Next part', () => this.next()))
    } else if (name === 'Subtitles') {
      list = [button('Off', () => this.pickSubtitle(null), () => !session.subtitle), ...session.subtitles.map((x) => button(text.track(x), () => this.pickSubtitle(x), () => session.subtitle === x || (!!session.subtitle && session.subtitle.Index === x.Index)))]
      if (session.subtitle && isText(session.subtitle)) list.push(more('Size'))
      if (session.subtitle && !session.isBurnedIn) list.push(more('Timing'))
    } else if (name === 'Audio') list = session.audios.map((x) => button(text.track(x, true), () => this.pickAudio(x), () => !!session.audio && session.audio.Index === x.Index))
    else if (name === 'Chapters') list = this.chapters.map((x, i, all) => button(x.name || `Chapter ${i + 1}`, () => this.seek(x.start), () => this.now >= x.start && (!all[i + 1] || this.now < all[i + 1].start)))
    else if (name === 'Quality') {
      const rate = session.bitrate == null ? usualRate() : session.bitrate
      list = ratesIncluding(rate).map(([value, words]) => button(words, () => this.again({ bitrate: value, tries: 0 }), () => value === rate))
    } else if (name === 'Size') {
      const value = h('div', 'button plain'), by = (way) => () => setPref('subtitleSize', step('subtitleSize', way))
      this.sized = () => { value.textContent = `${Math.round(prefs.subtitleSize)}%` }
      this.sized()
      list = [button('Smaller', by(-1)), button('Larger', by(1)), button('Reset', () => setPref('subtitleSize', usual.subtitleSize)), { el: value, isLabel: true, run() {} }]
    } else if (name === 'Timing') {
      const value = h('div', 'button plain'), write = () => { value.textContent = this.delay ? `${Math.abs(this.delay).toFixed(1)} s ${this.delay < 0 ? 'earlier' : 'later'}` : 'As in the file' }
      const by = (n) => () => { this.delay = Math.round((this.delay + n) * 10) / 10; this.subtitles.delay = this.delay; write() }
      write()
      list = [button('Earlier', by(-0.1)), button('Later', by(0.1)), button('Reset', () => { this.delay = 0; this.subtitles.delay = 0; write() }), { el: value, isLabel: true, run() {} }]
    }
    for (const one of list) { const { run } = one; one.run = () => { run(); this.options.refresh(); if (this.choice === name && name === 'Subtitles') this.openChoice(name, true) } }
    const hadFocus = this.focus === 'options', buttons = new Buttons(list.filter((x) => !x.isLabel), '', name)
    for (const one of list) if (one.isLabel) buttons.strip.appendChild(one.el)
    if (isQuiet) buttons.at = Math.min(this.options.at, Math.max(0, buttons.list.length - 1))
    else if (!name) buttons.at = Math.max(0, list.findIndex((x) => x.name === from))
    else if (name === 'Subtitles' && (from === 'Size' || from === 'Timing')) buttons.at = Math.max(0, buttons.list.findIndex((x) => x.el.textContent === from))
    else buttons.at = Math.max(0, buttons.list.findIndex((x) => x.isOn && x.isOn()))
    buttons.refresh()
    this.hud.replaceChild(buttons.el, this.options.el)
    if (!isQuiet) arrive(buttons.el, 200)
    this.options = buttons
    if (hadFocus && buttons.isReady) buttons.focus()
    else if (hadFocus) this.setFocus('time')
  }
  choiceButton(name) { const one = button(name, () => this.openChoice(name)); one.name = name; return one }

  // Drawing

  drawName() {
    const x = this.full, isEpisode = x.Type === 'Episode' && x.SeriesName
    const under = isEpisode ? [text.code(x), x.Name].filter(Boolean).join(' · ') : this.isLive ? (x.CurrentProgram && x.CurrentProgram.Name) || '' : text.year(x)
    put(this.what, h('b', '', isEpisode ? x.SeriesName : x.Name), under ? h('span', '', under) : null)
  }
  drawState() { put(this.state, icon(this.offersPlay ? 'play' : 'pause').firstChild) }
  drawBar() {
    const { length } = this
    Array.from(this.bar.querySelectorAll('u')).forEach((x) => x.remove())
    if (length) this.chapters.forEach((x) => { if (x.start > 1 && x.start < length) { const mark = h('u'); mark.style.left = `${x.start / length * 100}%`; this.bar.appendChild(mark) } })
  }
  drawTime() {
    const { length } = this, now = this.aim == null ? this.now : this.aim
    this.el.classList.toggle('endless', !length)
    if (!length) { this.ends.textContent = ''; this.rest.textContent = this.isLive ? 'Live' : ''; return }
    const share = Math.max(0, Math.min(1, now / length)), rest = Math.max(0, length - now)
    move(this.done, (share - 1) * this.width, 0)
    move(this.knob, share * this.width, 0)
    this.rest.textContent = prefs.showsRemainingTime ? `-${text.clock(rest)}` : `${text.clock(now)} / ${text.clock(length)}`
    this.ends.textContent = `Ends at ${new Date(Date.now() + rest * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}`
  }
  /** The time under the mark, with a picture when the server has made them. */
  drawPeek(at) {
    clearTimeout(this.peekTimer)
    const list = this.chapters, chapter = list.length > 1 ? list.filter((x) => x.start <= at).pop() : null, x = 158 + this.width * at / this.length
    put(this.peek, this.preview(at), text.clock(at), chapter && chapter.name && !/^chapter \d+$/i.test(chapter.name) ? h('span', '', chapter.name) : null)
    // It glides along, but doesn't come in from where it was last.
    this.peek.classList.toggle('still', !this.peek.classList.contains('on'))
    move(this.peek, Math.max(290, Math.min(1630, x)), 0)
    this.peek.classList.add('on')
  }
  preview(at) {
    const all = (this.full.Trickplay || {})[this.session && this.session.source.Id]
    if (!all) return null
    const width = Object.keys(all).map(Number).sort((a, b) => Math.abs(a - 400) - Math.abs(b - 400))[0], info = all[width]
    if (!info || !info.Interval) return null
    const n = Math.min(info.ThumbnailCount - 1, Math.floor(at * 1000 / info.Interval)), perTile = info.TileWidth * info.TileHeight, tile = Math.floor(n / perTile), place = n % perTile, scale = 400 / info.Width
    const url = (i) => app.client.url(`/Videos/${this.item.Id}/Trickplay/${width}/${i}.jpg`, { mediaSourceId: this.session.source.Id, ApiKey: app.client.token })
    if ((tile + 1) * perTile < info.ThumbnailCount) new Image().src = url(tile + 1)
    const el = h('div')
    el.style.cssText = `width:400px;height:${Math.round(info.Height * scale)}px;margin-left:-200px;background-image:url("${url(tile)}");background-size:${info.TileWidth * 400}px ${info.TileHeight * info.Height * scale}px;background-position:-${(place % info.TileWidth) * 400}px -${Math.floor(place / info.TileWidth) * info.Height * scale}px`
    return el
  }
}
const add = (el, ...children) => { children.forEach((x) => el.appendChild(x)); return el }

/** The TV puts up its screen saver when nothing is pressed, unless it's told that something is on. */
function keepAwake(is) {
  try { const { appcommon } = window.webapis; appcommon.setScreenSaver(is ? appcommon.AppCommonScreenSaverState.SCREEN_SAVER_OFF : appcommon.AppCommonScreenSaverState.SCREEN_SAVER_ON) } catch (e) { /* Not a TV. */ }
}
