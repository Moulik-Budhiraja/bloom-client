// The player: the video, what's drawn over it, and what the remote does while it's on.
import { arrive, depart, move } from './motion.js'
import { app, changed, close as closePage, open as openPage, serverName, top, trouble } from './app.js'
import * as art from './art.js'
import { TICKS } from './api.js'
import { accountKey, read, write } from './store.js'
import { unhide } from './remembered.js'
import { prefs, ratesIncluding, setPref, step, usual, usualRate } from './preferences.js'
import { subtitlePlace, subtitleStyle } from './look.js'
import { stopTheme } from './theme.js'
import * as text from './text.js'
import { Buttons, button, h, icon, Message, picture, put } from './ui.js'
import { ElementEngine, isStarting, isTV, PlaneEngine } from './engines.js'
import { isLG, keepAwake } from './tv.js'
import { canReadFile, carryOn, isPGS, isText, makeSession, neighbours, pick, pickedFor, report, startOf } from './session.js'
import { readAhead, subtitleFile, Subtitles } from './subtitles.js'
import { Behind } from './title.js'
import { canOpenSubtitles, openSubtitles } from './shell.js'
import { FindSubtitles } from './findSubtitles.js'

// Getting ready: the server's answer for titles that may be played next, and one of them opened up to its first picture.

const answers = new Map()
let warm = null
const MATTERS = ['maxHeight', 'hdr', 'audioChannels', 'resumeRewind', 'burnInSubtitles', 'SubtitleMode', 'SubtitleLanguagePreference', 'AudioLanguagePreference', 'PlayDefaultAudioTrack', 'RememberAudioSelections', 'RememberSubtitleSelections']
const keyOf = (item) => JSON.stringify([accountKey(app.account), app.client.base, app.client.token, item.Id, pickedFor(item), usualRate(), MATTERS.map((name) => prefs[name])])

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
  if (!item || !app.client || app.player || app.listener || item.Type === 'TvChannel' || isStarting()) return
  const key = keyOf(item), start = startOf(item), answer = answerFor(item).catch(() => null)
  // LG's TVs have one decoder for everything, and the music on a title's page needs it.
  if (!opens || isLG() || (warm && warm.key === key && warm.start === start)) return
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
const makeEngine = (on, offline) => { leave(); return !offline && isTV() ? new PlaneEngine(on) : new ElementEngine(on) }

/** How many episodes have come by themselves since anyone pressed a button. */
let autoplayed = 0
/** Whoever uses the remote, or another device in its place, is still watching. */
export const someoneIsThere = () => { autoplayed = 0 }
/** `options` can have `from` in seconds, `queue`, the parts that follow, and `trailers`, how many of what's left are only there before a film. */
export function play(item, options = {}) {
  if (!item || !app.client) return
  if (!options.isAutomatic) autoplayed = 0
  if (isStarting()) { window.onload = () => play(item, options); return }
  if (options.offline && app.sync && app.sync.isActive) {
    options.offline.release()
    return openPage(trouble('Leave SyncPlay before playing a download.', [button('Back', closePage)]))
  }
  if (!options.offline && !options.local && !options.group && !options.isAutomatic && !app.player && app.devices && app.devices.target) return app.devices.send(item, options)
  if (!options.group && app.sync && app.sync.isActive) return app.sync.offer(item, options.from == null ? startOf(item) : options.from, options.queue)
  const last = app.player, page = top()
  if (app.listener) app.listener.leave()
  if (last) last.leave(true)
  if (page && page.covered) page.covered()
  app.player = new Player(item, options, !!last)
}

const speedKey = () => `speed ${accountKey(app.account)}`
const look = { Size: ['subtitleSize', 'Smaller', 'Larger'], Height: ['subtitlePosition', 'Lower', 'Higher'], Background: ['subtitleBackground', 'Lighter', 'Darker'] }
const parent = { Size: 'Subtitles', Height: 'Subtitles', Background: 'Subtitles', Timing: 'Subtitles', 'Second subtitles': 'Subtitles', 'Second timing': 'Second subtitles', 'Find subtitles': 'Subtitles', Results: 'Find subtitles' }
const SKIPS = { Intro: 'Skip intro', Recap: 'Skip recap', Outro: 'Skip credits', Commercial: 'Skip ad', Preview: 'Skip preview' }

export class Player {
  constructor(item, options, isNext) {
    Object.assign(this, { isNext, item, full: item, queue: options.queue || [], segments: [], passed: [], before: null, after: null, focus: null, delay: 0, isLive: item.Type === 'TvChannel' })
    this.group = options.group
    this.offline = options.offline
    this.file = options.file
    this.fileSelected = options.fileSelected
    this.movieOptions = options.movieOptions
    this.history = options.history || []
    this.audioDelay = 0
    this.speed = this.group || this.isLive || options.trailers ? 1 : options.speed || (prefs.rememberSpeed && read(speedKey())) || 1
    this.mode = options.mode || 'Fit'
    this.repeat = options.repeat || 'RepeatNone'
    this.sleepTimer = options.sleepTimer
    this.isChosen = options.subtitle != null && options.subtitle >= 0
    this.trailers = options.trailers || 0
    this.wantsTrailers = !this.offline && prefs.cinemaMode && item.Type === 'Movie' && !this.group && options.trailers == null && (options.from == null ? startOf(item) : options.from) === 0
    this.isPaused = !!this.group
    stopTheme(true)
    this.build()
    this.start(options)
    this.timer = setInterval(() => this.tick(), 200)
  }

  drawLook() {
    this.subs.style.bottom = `${subtitlePlace()}px`
    this.words.style.cssText = subtitleStyle()
    this.otherWords.style.cssText = subtitleStyle()
    // The time takes more room when it says how long all of it is.
    this.width = Math.round(1672 - (prefs.showsRemainingTime ? 158 : 288) * Math.max(1, prefs.textSize / 100))
    this.bar.style.width = `${this.width}px`
    this.drawTime()
  }
  preferencesChanged() { this.drawLook(); if (['Size', 'Height', 'Background'].includes(this.choice)) this.sized() }

  build() {
    this.cover = h('div', 'cover', this.offline ? null : new Behind(this.item, true).el)
    this.pgs = h('canvas', 'pgs')
    this.pgs.width = 1920; this.pgs.height = 1080
    this.words = h('p')
    this.subs = h('div', 'subs', this.words)
    this.otherWords = h('p')
    this.other = h('div', 'subs', this.otherWords)
    this.other.style.cssText = 'bottom:auto;top:56px'
    this.info = h('div', 'about')
    this.info.style.cssText = 'position:absolute;left:90px;bottom:320px;padding:0;margin:0;text-shadow:0 2px 8px #000'
    this.notice = h('div', 'together')
    this.notice.style.cssText = 'top:168px;right:90px;max-width:1200px'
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
    this.shade = h('div', 'shade')
    this.hud = h('div', 'hud', this.shade, this.what, this.ends, this.together, this.info, this.notice, this.state, this.bar, this.rest, this.peek, this.options.el)
    this.prompt = h('div', 'prompt')
    this.wait = h('div', 'wait')
    this.el = h('div', '', this.cover, this.pgs, this.subs, this.other, h('div', 'low'), this.hud, this.prompt, this.wait)
    this.el.id = 'player'
    this.subtitles = new Subtitles(this.words, this.pgs)
    this.second = new Subtitles(this.otherWords)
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
    this.wants = this.group ? !!this.group.playing && !this.isPaused : !this.isPaused
    this.isOpening = true
    this.isMoving = true
    this.setWaiting(true)
    this.time = options.from != null ? options.from : this.isLive ? 0 : startOf(this.item)
    try {
      if (this.wantsTrailers) {
        this.wantsTrailers = false
        const list = await app.client.intros(this.item.Id).catch(() => [])
        if (!isMine()) return
        if (list.length) return play(list[0], { from: 0, queue: list.slice(1).concat(this.item, this.queue), trailers: list.length, movieOptions: options, sleepTimer: this.sleepTimer })
      }
      const isPlain = !this.offline && !['source', 'audio', 'subtitle', 'bitrate', 'tries', 'isDrawn', 'group'].some((x) => options[x] != null), key = keyOf(this.item)
      let engine = null, words = null
      if (isPlain && warm && warm.key === key && warm.engine && warm.engine.state !== 'failed') { ({ engine, words } = warm); this.session = warm.session; warm = null } else drop()
      const session = this.offline ? this.savedSession() : engine ? this.session : isPlain && !this.isLive ? await answerFor(this.item) : await makeSession(this.item, options)
      answers.delete(key)
      if (!isMine()) { if (engine) engine.close(); return }
      session.start = this.time
      session.repeat = this.repeat
      this.session = session
      if (this.file) {
        session.subtitles = session.subtitles.concat(this.file)
        if (this.fileSelected) session.subtitle = this.file
      }
      this.full = session.full
      this.drawName()
      this.drawBar()
      if (!this.offline && !this.isLearned) { this.isLearned = true; this.learn() }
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
        this.engine = makeEngine(on, this.offline)
        this.engine.open(session.url, { start: this.time, is4K: session.is4K, offline: !!this.offline })
      }
      if (this.isMine(round) && this.wants) this.engine.play()
      if (!isMine()) return
      this.subtitles.delay = this.delay
      if (!session.isBurnedIn) this.useSubtitle(session.subtitle, words)
      if (this.secondTrack) this.pickSecond(this.secondChoices.find((x) => x.Index === this.secondTrack.Index))
      this.drawOptions()
      this.drawTime()
    } catch (error) {
      if (!isMine()) return
      if (this.offline) return void setTimeout(() => { if (isMine()) this.failed() }, 0)
      if (options.isDrawn) this.again({ subtitle: -1 }); else if (this.trailers && error.status !== 0) this.next(); else this.giveUp(error.status === 0 ? `${serverName()} isn’t answering` : error.message)
    }
  }
  savedSession() {
    const source = (this.item.MediaSources || [])[0] || {}
    return { item: this.item, full: this.item, source, url: this.offline.url, isDirect: true, method: 'Download', length: text.seconds(this.item), audios: [], subtitles: [], video: (source.MediaStreams || []).find((x) => x.Type === 'Video') }
  }
  isMine(round) { return this.round === round && !this.isGone }

  prepared(round) {
    this.tune()
    if (!this.isMine(round)) return
    if (this.mode !== 'Fit' && !this.engine.picture(this.mode)) this.mode = 'Fit'
    if (this.speed !== 1 && (!this.speeds.includes(this.speed) || !this.setSpeed(this.speed))) this.speed = 1
    if (this.audioDelay && this.engine.canDelayAudio) this.engine.delayAudio(this.audioDelay)
    if (!this.group) {
      if (!this.wants) { this.isOpening = false; this.setWaiting(false); this.show('time') }
      return
    }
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
    this.noSpeed = false
    // Track numbers are only meaningful within one version.
    if (change.source && change.source !== session.source.Id) {
      this.secondTrack = null
      return this.start({ from, source: change.source, bitrate: session.bitrate, subtitle: this.fileSelected ? -1 : undefined })
    }
    this.start(Object.assign({ from, source: session.source.Id, audio: session.audio ? session.audio.Index : undefined, subtitle: session.subtitle && !session.subtitle.localLines ? session.subtitle.Index : -1, bitrate: session.bitrate, tries: session.tries, isDrawn: session.isDrawn && change.subtitle == null }, change))
  }
  /** Lets go of the video, and tells the server. */
  close() {
    if (this.engine) { this.time = this.isOver ? this.length : this.now; this.engine.close(); this.engine = null }
    this.subtitles.stop()
    this.second.stop()
    this.rateCheck = null
    if (this.offline) {
      if (this.isReported) this.offline.onProgress(this.time, !!this.isOver)
      this.offline.release()
      return Promise.resolve()
    }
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
    if (!this.isReported) {
      this.isReported = true
      this.reportedAt = Date.now()
      if (!this.offline) { report(this.session, 'start', { time: this.now, isPaused: false }); unhide(this.session.item) }
    }
    if (this.isLive && !this.wasShown) { this.wasShown = true; this.show('time') }
  }
  failed() {
    if (this.offline) {
      this.leave()
      return openPage(trouble('This TV can’t play the downloaded file.', [button('Back', closePage)]))
    }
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
    // Slow account lookups shouldn't delay skip prompts or playback.
    if (!isLive && app.client.me) {
      const { client } = app
      client.me().then((user) => {
        const Policy = user && user.Policy
        if (this.isGone || client !== app.client || !Policy || !(Policy.EnableSubtitleManagement || Policy.IsAdministrator)) return
        this.find = new FindSubtitles(client, this, prefs.SubtitleLanguagePreference)
        this.drawOptions()
      }, () => {})
    }
    const [segments, around] = await Promise.all([
      !isLive && ['Episode', 'Movie'].includes(item.Type) ? quiet(app.client.segments(item.Id), []) : [], quiet(neighbours(item), { before: null, after: null }),
    ])
    if (this.isGone) return
    this.segments = segments
    this.related = around.list || []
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
    if (!this.isOpening) {
      this.subtitles.at(now)
      if (this.secondTrack) this.second.at(now)
      if (this.rateCheck) this.checkSpeed(now)
      if (this.sleepTimer && this.sleepTimer.at <= Date.now()) {
        this.sleepTimer = null
        this.applyPlay(false)
        this.drawOptions()
        this.show('time')
      }
    }
    if (this.isShown) {
      this.drawTime()
      if (!this.isPaused && !this.choice && this.aim == null && Date.now() - this.usedAt > prefs.controlsSeconds * 1000) this.hide()
    }
    if (this.isReported && Date.now() - this.reportedAt > 10000) this.tell()
    if (!this.isOpening && this.aim == null) this.ask(now)
  }
  tell() {
    if (!this.isReported) return
    this.reportedAt = Date.now()
    if (this.offline) this.offline.onProgress(this.now)
    else report(this.session, 'progress', { time: this.now, isPaused: !!this.isPaused })
  }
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
    if (this.rateCheck) this.rateCheck = {}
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
    if (!this.group && !this.stopsHere && this.after && !this.isLive && !this.trailers && prefs.playNext && this.length > 300 && isNearEnd && !this.passed.includes('next')) kind = 'next'
    if (kind !== this.asked) this.showPrompt(kind, segment)
    if (kind === 'next') this.when.textContent = left < 60 ? `Next episode in ${Math.ceil(left)}` : 'Next episode'
  }
  /** Goes to what comes after a part. Credits that nothing follows are the end, as far as the next episode goes. */
  pass(segment, isAutomatic) {
    this.passed.push(segment)
    if (segment.type !== 'Outro' || segment.end < this.length - 5 || !this.after) return this.seek(segment.end)
    if (!isAutomatic && !this.stopsHere) return this.next()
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
    if (trailers) {
      const carry = trailers === 1 ? this.movieOptions : { movieOptions: this.movieOptions }
      return play(after, Object.assign({}, carry, { queue: queue.slice(1), from: 0, isAutomatic, trailers: trailers - 1, sleepTimer: this.sleepTimer }))
    }
    return this.follow(after, { queue: queue.slice(1), history: queue.length ? this.history.concat(this.item) : [], from: queue.length ? 0 : undefined, isAutomatic })
  }
  follow(item, options) {
    play(item, Object.assign({ speed: this.speed, mode: this.mode, repeat: this.repeat, sleepTimer: this.sleepTimer, local: true }, options))
  }
  get playlist() { return this.history.concat(this.item, this.queue) }
  jump(index, isAutomatic = false) {
    const list = this.playlist
    this.follow(list[index], { from: 0, queue: list.slice(index + 1), history: list.slice(0, index), trailers: 0, isAutomatic })
  }
  previous() {
    if (this.group) return this.group.move(false)
    if (this.now > 8 && !this.isLive) this.seek(0)
    else if (this.history.length) this.jump(this.history.length - 1)
    else if (this.before) this.follow(this.before)
  }
  get stopsHere() { return (this.sleepTimer && this.sleepTimer.end) || this.repeat === 'RepeatOne' }
  ended() {
    this.time = this.length
    if (this.offline) { this.isOver = true; return this.leave() }
    if (this.group) {
      // The server may already have advanced while the next title is being fetched.
      if (!this.group.loading && this.group.player === this) this.next()
      return
    }
    if (this.sleepTimer && this.sleepTimer.end) return this.leave()
    if (this.repeat === 'RepeatOne') {
      const { source, audio, subtitle, bitrate } = this.session
      return this.follow(this.item, {
        from: 0, source: source.Id, audio: audio && audio.Index, subtitle: subtitle && !subtitle.localLines ? subtitle.Index : -1,
        file: this.file, fileSelected: this.fileSelected, bitrate, history: this.history, queue: this.queue, trailers: 0, isAutomatic: true,
      })
    }
    if (this.repeat === 'RepeatAll') return this.jump(this.queue.length ? this.history.length + 1 : 0, true)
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
    openPage(new Message('Still watching?', [{ el: h('div', 'button', icon('play'), 'Keep watching'), run: () => { closePage(); this.follow(after, { queue: queue.slice(1), history: queue.length ? this.history.concat(this.item) : [], from: queue.length ? 0 : undefined }) } }, button('Stop', closePage)]))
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
      if (key === 'ok' && times) return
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
    if (this.choice) return this.openChoice(parent[this.choice] || null)
    if (this.isShown) return this.hide()
    if (this.focus === 'prompt') { this.passed.push(this.asked); if (this.asked === 'next') this.passed.push(...this.segments.filter((x) => x.type === 'Outro')); return this.showPrompt(null) }
    return this.leave()
  }

  show(focus) {
    this.usedAt = Date.now()
    if (!this.isShown) { this.isShown = true; this.el.classList.add('live'); this.other.style.top = '340px'; this.drawTime() }
    if (this.focus !== focus) this.setFocus(focus)
  }
  hide() {
    this.isShown = false
    this.el.classList.remove('live')
    this.other.style.top = '56px'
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
    clearTimeout(this.noticeTimer); clearInterval(this.timer); clearTimeout(this.aimTimer); clearTimeout(this.tellTimer); clearTimeout(this.peekTimer)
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
    if (this.offline) this.tell()
    else if (this.isReported) report(this.session, 'progress', { time: this.now, isPaused: true })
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
      else { this.session.subtitle = null; this.pickSecond(null); this.drawOptions() }
    }, words, this.now)
  }
  pickSubtitle(stream) {
    const { session } = this
    this.fileSelected = !!(stream && stream.localLines)
    if (!this.fileSelected && !this.offline) pick(this.item, { subtitle: stream, isOff: !stream })
    this.isChosen = true
    if (!stream || (this.secondTrack && this.secondTrack.Index === stream.Index)) this.pickSecond(null)
    if (session.isBurnedIn || (stream && !this.fileSelected && ((!isText(stream) && !isPGS(stream)) || (prefs.burnInSubtitles && !session.isDirect)))) { this.again({ subtitle: stream && !this.fileSelected ? stream.Index : -1 }); return }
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

  openFile() {
    openSubtitles((content) => {
      if (this.isGone || content === '') return
      const lines = content && subtitleFile(content)
      if (!lines || !lines.length) { this.flash('Couldn’t open that file. Choose an SRT, VTT or ASS file.'); return }
      this.file = { Index: -2, IsExternal: true, IsTextSubtitleStream: true, Title: 'Subtitle file', localLines: lines }
      this.session.subtitles = this.session.subtitles.filter((x) => !x.localLines).concat(this.file)
      this.pickSubtitle(this.file)
      this.openChoice('Subtitles')
    })
  }
  get secondChoices() {
    const { source, subtitle, subtitles } = this.session
    return subtitle ? subtitles.filter((x) => x.Index !== subtitle.Index && (isText(x) || (isPGS(x) && !x.IsExternal && canReadFile(source)))) : []
  }
  pickSecond(stream) {
    this.secondTrack = stream || null
    this.second.use(this.session, stream, () => {
      this.secondTrack = null
      this.flash('Couldn’t read those subtitles')
      this.drawOptions()
    }, null, this.now)
  }
  flash(words) {
    clearTimeout(this.noticeTimer)
    this.notice.textContent = words
    this.noticeTimer = setTimeout(() => { this.notice.textContent = '' }, 3500)
  }
  get speeds() { return !this.group && !this.isLive && this.engine && !this.noSpeed ? this.engine.speeds(this.session) : [] }
  setSpeed(speed, manual = false) {
    if (!this.speeds.includes(speed) || !this.engine.speed(speed)) {
      this.flash('That speed isn’t available for this video')
      return false
    }
    if (manual && prefs.rememberSpeed) write(speedKey(), speed)
    this.speed = this.session.speed = speed
    this.rateCheck = speed === 1 || this.engine instanceof PlaneEngine ? null : {}
    this.drawTime()
    this.tell()
    return true
  }
  /** Some TVs accept a change but keep playing at 1×, for example with receiver passthrough. */
  checkSpeed(now) {
    const check = this.rateCheck
    if (this.isPaused || this.waitsSince || this.engine.isSeeking || document.hidden) { this.rateCheck = {}; return }
    if (!check.start) { check.start = Date.now(); check.from = now; return }
    const seconds = (Date.now() - check.start) / 1000
    if (seconds < 3) return
    this.rateCheck = null
    if (Math.abs((now - check.from) / seconds - 1) > 0.12) return
    if (prefs.rememberSpeed && read(speedKey()) === this.speed) write(speedKey(), 1)
    if (this.setSpeed(1)) {
      this.noSpeed = true
      this.flash('This TV can only play this video at 1×')
      if (this.choice === 'Speed') this.openChoice(null)
      else this.drawOptions()
    }
  }

  drawOptions() { this.openChoice(this.choice, true) }
  /** The line of options, or the choices of one of them in its place. */
  openChoice(name, isQuiet) {
    const { session } = this
    const from = this.choice
    this.choice = name
    if (from === 'Chapters' && name !== from) this.peek.classList.remove('on')
    if (name !== from && (from === 'About' || from === 'Playback info')) {
      this.shade.style.backgroundColor = ''
      this.hud.style.zIndex = ''
      put(this.info)
    }
    this.el.classList.toggle('chooses', !!name)
    const more = (title) => ({ name: title, el: h('div', 'button', title, icon('next')), run: () => this.openChoice(title) })
    let list = []
    if (!name) {
      if (session && (session.subtitles.length || this.find || canOpenSubtitles())) list.push(this.choiceButton('Subtitles'))
      if (session && session.audios.length > 1) list.push(this.choiceButton('Audio'))
      if (this.engine && this.engine.canDelayAudio) list.push(this.choiceButton('Audio timing'))
      if (this.chapters.length > 1) list.push(this.choiceButton('Chapters'))
      if (session && !this.isLive && !this.offline) list.push(this.choiceButton('Quality'))
      if (this.speeds.length) list.push(this.choiceButton('Speed'))
      if (!this.group && !this.trailers && this.related && this.related.length > 1) list.push(this.choiceButton(this.isLive ? 'Channels' : 'Episodes'))
      if (!this.group && !this.trailers && (this.queue.length || this.history.length)) list.push(this.choiceButton('Queue'))
      if (this.group) {
        const info = this.group.info
        if (info && info.PlayingItemIndex > 0) list.push(button('Previous', () => this.previous()))
        if (info && info.PlayingItemIndex + 1 < info.Playlist.length) list.push(button('Next', () => this.next()))
        list.push(button('Leave group', () => this.group.leave()))
      } else if (this.isLive) { if (this.before) list.push(button('Previous channel', () => play(this.before))); if (this.after) list.push(button('Next channel', () => play(this.after))) } else if (this.after) list.push(button(this.trailers > 1 ? 'Next trailer' : this.trailers ? 'Skip to the movie' : this.after.Type === 'Episode' ? 'Next episode' : 'Next part', () => this.next()))
      if (!this.offline && !this.isLive && (this.full.MediaSources || []).length > 1) list.push(this.choiceButton('Version'))
      if (this.engine) list.push(this.choiceButton('Picture'))
      if (!this.group) {
        list.push(this.choiceButton('Sleep timer'))
        if (!this.offline && !this.isLive && !this.trailers) list.push(this.choiceButton('Repeat'))
      }
      if (this.full.Overview || (this.full.CurrentProgram && this.full.CurrentProgram.Overview)) list.push(this.choiceButton('About'))
      list.push(this.choiceButton('Playback info'))
    } else if (name === 'Speed') list = this.speeds.map((x) => button(`${x}×`, () => this.setSpeed(x, true), () => x === this.speed))
    else if (name === 'Version') list = this.full.MediaSources.map((x, i) => button(text.versionName(x, i), () => { if (x.Id !== session.source.Id) this.again({ source: x.Id }) }, () => x.Id === session.source.Id))
    else if (name === 'Picture') list = this.engine ? this.engine.pictures.map((mode) => button(mode, () => { if (this.engine && this.engine.picture(mode)) this.mode = mode; else this.flash('That picture mode isn’t available') }, () => this.mode === mode)) : []
    else if (name === 'Sleep timer') {
      list = [button('Off', () => { this.sleepTimer = null }, () => !this.sleepTimer), ...[15, 30, 45, 60, 90].map((minutes) => button(`${minutes} min`, () => { this.sleepTimer = { minutes, at: Date.now() + minutes * 60000 } }, () => this.sleepTimer && this.sleepTimer.minutes === minutes))]
      if (!this.isLive && !this.trailers) list.push(button('End of this', () => { this.sleepTimer = { end: true } }, () => this.sleepTimer && this.sleepTimer.end))
    } else if (name === 'Repeat') {
      const modes = [['RepeatNone', 'Off'], ['RepeatOne', 'This']]
      if (this.queue.length || this.history.length) modes.push(['RepeatAll', 'Everything'])
      list = modes.map(([mode, label]) => button(label, () => { this.repeat = session.repeat = mode; this.tell() }, () => this.repeat === mode))
    } else if (name === 'About') {
      const item = this.full.CurrentProgram || this.full
      const cast = (item.People || []).map((x) => x.Name).filter(Boolean).slice(0, 8)
      const choices = [['Overview', item.Overview || this.full.Overview], ['Cast and crew', cast.join(', ')]].filter((x) => x[1])
      list = choices.map(([title, words]) => {
        const one = button(title, () => this.openChoice(null))
        one.focused = () => this.information(words)
        return one
      })
    } else if (name === 'Playback info') {
      const { source, video, audio } = session
      const method = { Download: 'Downloaded', DirectPlay: 'Direct play', DirectStream: 'Direct stream', Transcode: 'Transcoding' }[session.method]
      const details = [method, source.Container, video && video.Width && video.Height && `${video.Width} × ${video.Height}`, video && video.Codec, video && video.VideoRangeType, audio && audio.Codec, source.Bitrate && `${Math.round(source.Bitrate / 1e5) / 10} Mbps`].filter(Boolean)
      const sound = audio && text.track(audio, true)
      this.information([details.join(' · '), sound, session.subtitle && text.track(session.subtitle)].filter(Boolean).join(' · '))
      list = [button('Back', () => this.openChoice(null))]
    } else if (name === 'Queue' || name === 'Episodes' || name === 'Channels') {
      const queue = name === 'Queue', items = queue ? this.playlist : this.related
      list = items.map((x, i) => button([text.code(x), x.Name].filter(Boolean).join(' · '), () => queue ? this.jump(i) : this.follow(x, { repeat: 'RepeatNone' }), () => queue ? i === this.history.length : x.Id === this.item.Id))
    } else if (name === 'Subtitles') {
      list = [button('Off', () => this.pickSubtitle(null), () => !session.subtitle), ...session.subtitles.map((x) => button(text.track(x), () => this.pickSubtitle(x), () => session.subtitle === x || (!!session.subtitle && session.subtitle.Index === x.Index)))]
      if (this.secondChoices.length) list.push(more('Second subtitles'))
      if ((session.subtitle && !session.isBurnedIn && isText(session.subtitle)) || (this.secondTrack && isText(this.secondTrack))) list.push(more('Size'), more('Height'), more('Background'))
      if (session.subtitle && !session.isBurnedIn) list.push(more('Timing'))
      if (this.find) list.push(more('Find subtitles'))
      if (canOpenSubtitles()) list.push(button('Open a subtitle file', () => this.openFile()))
    } else if (name === 'Second subtitles') {
      list = [button('Off', () => this.pickSecond(null), () => !this.secondTrack), ...this.secondChoices.map((x) => button(text.track(x), () => this.pickSecond(x), () => this.secondTrack && this.secondTrack.Index === x.Index))]
      if (this.secondTrack) list.push(more('Second timing'))
    } else if (name === 'Find subtitles') list = this.find.choices()
    else if (name === 'Results') list = this.find.results()
    else if (name === 'Audio') list = session.audios.map((x) => button(text.track(x, true), () => this.pickAudio(x), () => !!session.audio && session.audio.Index === x.Index))
    else if (name === 'Chapters') list = this.chapters.map((x, i, all) => {
      const one = button(x.name || `Chapter ${i + 1}`, () => this.seek(x.start), () => this.now >= x.start && (!all[i + 1] || this.now < all[i + 1].start))
      one.focused = () => this.drawPeek(x.start)
      return one
    })
    else if (name === 'Quality') {
      const rate = session.bitrate == null ? usualRate() : session.bitrate
      list = ratesIncluding(rate).map(([value, words]) => button(words, () => this.again({ bitrate: value, tries: 0 }), () => value === rate))
    } else if (look[name]) {
      const [setting, less, more] = look[name]
      const value = h('div', 'button plain'), by = (way) => () => setPref(setting, step(setting, way))
      this.sized = () => { value.textContent = `${Math.round(prefs[setting])}%` }
      this.sized()
      list = [button(less, by(-1)), button(more, by(1)), button('Reset', () => setPref(setting, usual[setting])), { el: value, isLabel: true }]
    } else if (name === 'Audio timing') {
      const value = h('div', 'button plain')
      const write = () => { value.textContent = this.audioDelay ? `${Math.abs(this.audioDelay).toFixed(2)} s ${this.audioDelay < 0 ? 'earlier' : 'later'}` : 'As in the file' }
      const by = (n) => () => {
        this.audioDelay = n ? Math.max(-5, Math.min(5, Math.round((this.audioDelay + n) * 20) / 20)) : 0
        this.engine.delayAudio(this.audioDelay)
        write()
      }
      write()
      list = [button('Earlier', by(-0.05)), button('Later', by(0.05)), button('Reset', by(0)), { el: value, isLabel: true }]
    } else if (name === 'Timing' || name === 'Second timing') {
      const track = name === 'Timing' ? this.subtitles : this.second
      const value = h('div', 'button plain'), write = () => { value.textContent = track.delay ? `${Math.abs(track.delay).toFixed(1)} s ${track.delay < 0 ? 'earlier' : 'later'}` : 'As in the file' }
      const by = (n) => () => { track.delay = n ? Math.round((track.delay + n) * 10) / 10 : 0; this.delay = this.subtitles.delay; write() }
      write()
      list = [button('Earlier', by(-0.1)), button('Later', by(0.1)), button('Reset', by(0)), { el: value, isLabel: true }]
    }
    for (const one of list) {
      if (one.isLabel) continue
      one.el.style.cssText = 'max-width:1180px;overflow:hidden;text-overflow:ellipsis'
      const { run } = one
      one.run = () => {
        if (!this.engine || this.isGone) return
        run()
        this.options.refresh()
        if (this.choice === name && (name === 'Subtitles' || name === 'Second subtitles')) this.openChoice(name, true)
      }
    }
    const hadFocus = this.focus === 'options', buttons = new Buttons(list, '', name)
    if (isQuiet) {
      // New controls can arrive with episode or subtitle permissions while someone is using the row.
      const selected = this.options.list[this.options.at]
      const index = selected && selected.name ? buttons.list.findIndex((x) => x.name === selected.name) : -1
      buttons.at = index >= 0 ? index : Math.min(this.options.at, Math.max(0, buttons.list.length - 1))
    }
    else if (!name || parent[from] === name) buttons.at = Math.max(0, list.findIndex((x) => x.name === from))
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

  information(words) {
    this.hud.style.zIndex = '4'
    this.shade.style.backgroundColor = 'rgba(0,0,0,.64)'
    put(this.info, h('p', '', words))
  }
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
    this.ends.textContent = `Ends at ${new Date(Date.now() + rest * 1000 / this.speed).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}`
  }
  /** The time under the mark, with a picture when the server has made them. */
  drawPeek(at) {
    clearTimeout(this.peekTimer)
    const list = this.chapters, chapter = list.length > 1 ? list.filter((x) => x.start <= at).pop() : null, x = this.length ? 158 + this.width * at / this.length : 960
    put(this.peek, this.preview(at), text.clock(at), chapter && chapter.name && !/^chapter \d+$/i.test(chapter.name) ? h('span', '', chapter.name) : null)
    // It glides along, but doesn't come in from where it was last.
    this.peek.classList.toggle('still', !this.peek.classList.contains('on'))
    move(this.peek, Math.max(290, Math.min(1630, x)), 0)
    this.peek.classList.add('on')
  }
  preview(at) {
    if (this.offline) return null
    const all = (this.full.Trickplay || {})[this.session && this.session.source.Id]
    if (!all) {
      const chapters = this.full.Chapters || []
      const index = chapters.findIndex((x) => x.StartPositionTicks / TICKS > at)
      const atChapter = (index === -1 ? chapters.length : index) - 1, chapter = chapters[atChapter]
      if (!chapter || !chapter.ImageTag) return null
      const url = app.client.url(`/Items/${this.item.Id}/Images/Chapter/${atChapter}`, { tag: chapter.ImageTag, maxWidth: 400 })
      const el = h('div')
      el.style.cssText = `width:400px;height:225px;margin-left:-200px;background-image:url("${url}");background-size:cover`
      return el
    }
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
