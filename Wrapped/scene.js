// Short scenes out of the person's own movies and episodes. The list says what's worth seeing, and the file's subtitles say where it is.
import { seconds, TICKS } from './history.js'

/** Words without case, accents, punctuation or what subtitles add to them. */
export const plain = (words) => (words || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/['’]/g, '').toLowerCase().replace(/[^a-z0-9\u0100-\uffff]+/g, ' ').trim()
const lineOf = (text) => plain(text.replace(/\{[^}]*\}|<[^>]*>|\[[^\]]*\]|\([^)]*\)|\\[Nnh]/g, ' ').replace(/^\s*[A-Z][A-Z .'-]+:/gm, ' '))

/**
 * Where a line is said, as `{ from, to }` in seconds, or null. `events` is what Jellyfin makes of subtitles. A line can be spread over several of them.
 * With `near` it's the one closest to there, for words that come more than once.
 */
export function findLine(events, say, near) {
  const wanted = plain(say).split(' ').filter(Boolean)
  if (!wanted.length) return null
  const words = []
  events.forEach((event, i) => { for (const word of lineOf(event.Text || '').split(' ')) if (word) words.push([word, i]) })
  const found = []
  for (let i = 0; i <= words.length - wanted.length; i++) {
    let k = 0
    while (k < wanted.length && words[i + k][0] === wanted[k]) k++
    if (k < wanted.length) continue
    const from = events[words[i][1]].StartPositionTicks / TICKS, last = events[words[i + k - 1][1]], to = last.EndPositionTicks / TICKS
    // Words that only follow each other because nobody spoke in between aren't one line.
    if (to - from < 25) found.push({ from, to })
  }
  if (!found.length) return null
  return near == null ? found[0] : found.sort((a, b) => Math.abs(a.from - near) - Math.abs(b.from - near))[0]
}

const isEnglish = (stream) => /^en/i.test(stream.Language || '')
/** The subtitles worth looking through: words rather than pictures, in English, and those beside the film first, which the server has at once. */
export function subtitlesOf(source) {
  const all = (source.MediaStreams || []).filter((x) => x.Type === 'Subtitle' && x.IsTextSubtitleStream && (isEnglish(x) || !x.Language || x.Language === 'und') && !x.IsForced)
  return all.sort((a, b) => isEnglish(b) - isEnglish(a) || !!b.IsExternal - !!a.IsExternal || a.Index - b.Index).slice(0, 3)
}

const within = (ms, promise) => new Promise((resolve, reject) => { const timer = setTimeout(() => reject(new Error('late')), ms); promise.then((x) => { clearTimeout(timer); resolve(x) }, (e) => { clearTimeout(timer); reject(e) }) })

/** Finds one moment in a file. Gives `{ item, source, say, from, to, spoken }`, all in seconds from the start of the file, or null. */
export async function findScene(get, user, item, moment) {
  const whole = (await get('/Items', { userId: user, ids: item.Id, fields: 'MediaSources,MediaStreams' })).Items[0], source = whole && whole.MediaSources && whole.MediaSources[0]
  if (!source) return null
  const video = (source.MediaStreams || []).find((x) => x.Type === 'Video') || {}, isHeavy = video.Width > 2000 && !!video.VideoRange && video.VideoRange !== 'SDR'
  const length = (source.RunTimeTicks || 0) / TICKS || seconds(item), lead = moment.lead == null ? 5 : moment.lead, tail = moment.tail == null ? 2.5 : moment.tail
  const scene = (from, to, spoken) => { const start = Math.max(0, Math.min(from, length - 4)); return { item, source, isHeavy, say: moment.say && moment.say[0].toUpperCase() + moment.say.slice(1), from: start, to: Math.min(length - 0.5, Math.max(start + 4, Math.min(to, start + 22))), spoken: spoken == null ? null : spoken } }
  // In a file that's as long as the one the list goes by, everything is where it was in that one.
  if (moment.of && Math.abs(length - moment.of) < 1.5) return scene(moment.from, moment.to, moment.say && moment.lead != null ? moment.from + moment.lead : null)
  if (moment.say) for (const stream of subtitlesOf(source)) {
    // Taking them out of a big file for the first time can take the server a minute. A scene isn't worth that wait.
    const words = await within(25000, get(`/Videos/${item.Id}/${source.Id}/Subtitles/${stream.Index}/0/Stream.js`)).catch(() => null)
    const found = words && findLine(words.TrackEvents || [], moment.say, moment.from == null ? null : moment.from + (moment.of ? (length - moment.of) / 2 : 0))
    if (found) return scene(found.from - lead, found.to + tail, found.from)
  }
  return null
}

/**
 * Has the server make a scene, as an MP4 in parts that every screen can play, whatever the file is. It's fetched whole, so that nothing has to wait once it plays, and the server is done with it right away.
 * Puts `{ kind, parts, start }` in `scene.film`, with `start` for where the first part begins.
 */
export async function makeScene(scene, host, width, isWanted = () => true) {
  const session = `wrapped${Date.now().toString(36)}${Math.random().toString(36).slice(2, 8)}`, folder = `/videos/${scene.item.Id}/`
  const words = async (path, query) => (await host.fetch(path, query)).text(), bytes = async (path) => (await host.fetch(path)).arrayBuffer()
  const linesOf = (text) => text.split('\n').map((x) => x.trim()).filter(Boolean)
  try {
    const all = await words(`${folder}master.m3u8`, {
      MediaSourceId: scene.source.Id, DeviceId: host.device, PlaySessionId: session, VideoCodec: 'h264', AudioCodec: 'aac', MaxWidth: width, VideoBitrate: width > 1300 ? 8000000 : 5000000, AudioBitrate: 192000,
      TranscodingMaxAudioChannels: 2, SegmentContainer: 'mp4', MinSegments: 1, BreakOnNonKeyFrames: true, SubtitleMethod: 'Drop',
    })
    const main = folder + linesOf(all).find((x) => x[0] !== '#'), codecs = (/CODECS="([^"]+)"/.exec(all) || [])[1] || 'avc1.640028,mp4a.40.2'
    const list = await words(main), base = main.replace(/\?.*$/, '').replace(/[^/]*$/, ''), head = (/#EXT-X-MAP:URI="([^"]+)"/.exec(list) || [])[1], wanted = []
    let end = 0, length = 0, start = 0
    for (const line of linesOf(list)) {
      if (line.startsWith('#EXTINF:')) length = parseFloat(line.slice(8))
      else if (line[0] !== '#') {
        if (end + length > scene.from && end < scene.to) { if (!wanted.length) start = end; wanted.push(line) }
        end += length
      }
    }
    if (!wanted.length || !head) throw new Error('empty')
    const parts = []
    for (const line of wanted) {
      parts.push(await bytes(base + line))
      // The head comes after a part, or the server would begin at the start of the film.
      if (parts.length === 1) parts.unshift(await bytes(base + head))
      if (!isWanted()) return
    }
    scene.film = { kind: `video/mp4; codecs="${codecs}"`, parts, start }
  } finally {
    Promise.resolve(host.remove('/Videos/ActiveEncodings', { deviceId: host.device, playSessionId: session })).catch(() => {})
  }
}

/** How much of a picture's height is a black bar, at the top and at the foot alike. `rows` has the brightest of each row, from 0 to 255. Null when it's too dark to tell. */
export function barsOf(rows) {
  const first = rows.findIndex((x) => x > 24), last = rows.length - 1 - rows.slice().reverse().findIndex((x) => x > 24)
  if (first < 0 || last - first < rows.length * 0.4) return null
  const bar = Math.min(first, rows.length - 1 - last) / rows.length
  return bar > 0.03 ? bar : 0
}

/** Shows scenes. There's one element for all of them, because an iPhone only lets a video speak by itself when it was started by a press before. */
export class Film {
  constructor(on) {
    this.on = on
    this.shift = this.bars = 0
    const el = this.el = document.createElement('video')
    el.className = 'w-film'
    el.setAttribute('playsinline', '')
    el.setAttribute('webkit-playsinline', '')
    // An iPhone takes films in parts only from a page that has no other screen for them.
    el.disableRemotePlayback = true
    el.preload = 'auto'
    for (const name of ['playing', 'timeupdate', 'seeked']) el.addEventListener(name, () => { if (this.isWanted && this.isReady && !el.paused && !el.seeking && el.readyState > 2) this.on.playing() })
    el.addEventListener('error', () => { if (this.url) this.on.failed() })
  }
  static get Source() { return window.MediaSource || window.ManagedMediaSource }
  /** Has to be called while something is being pressed. */
  unlock() { this.el.muted = true; const done = this.el.play(); if (done) done.catch(() => {}); this.el.pause(); this.el.muted = false }
  open({ film, from }) {
    this.close()
    const { el } = this, source = new Film.Source(), url = this.url = URL.createObjectURL(source)
    const attempt = (run) => () => { if (this.url !== url) return; try { run() } catch (e) { this.on.failed() } }
    source.addEventListener('sourceopen', attempt(() => {
      if (source.readyState !== 'open' || source.sourceBuffers.length) return
      const buffer = source.addSourceBuffer(film.kind), left = film.parts.slice()
      buffer.addEventListener('error', attempt(() => this.on.failed()))
      buffer.addEventListener('updateend', attempt(() => {
        if (left.length) { buffer.appendBuffer(left.shift()); return }
        if (source.readyState !== 'open' || this.isReady) return
        source.endOfStream()
        // Its clock goes by the whole film, or it starts anew.
        const first = el.buffered.length ? el.buffered.start(0) : film.start
        this.shift = Math.abs(first - film.start) > 1 ? first - film.start : 0
        this.isReady = true
        el.currentTime = Math.max(first, from + this.shift) + 0.01
        if (this.isWanted) this.play()
      }))
      buffer.appendBuffer(left.shift())
    }))
    el.src = url
  }
  play() {
    this.isWanted = true
    if (!this.isReady) return
    const done = this.el.play()
    // Without its sound it's still a scene.
    if (done) done.catch((e) => { if (e && e.name === 'NotAllowedError' && this.isWanted) { this.el.muted = true; const again = this.el.play(); if (again) again.catch(() => this.on.failed()) } })
  }
  pause() { this.isWanted = false; this.el.pause() }
  mute(isMuted) { this.el.muted = isMuted }
  /** Looks for black bars that are part of the picture, twice a second, and says when there's something new. On a TV that doesn't let its video be looked at they stay. */
  look() {
    const now = Date.now(), w = 24, height = 90
    if ((this.hasLooked && !this.bars) || now - this.looked < 400) return false
    this.looked = now
    try {
      if (!this.canvas) this.canvas = Object.assign(document.createElement('canvas'), { width: w, height })
      const page = this.canvas.getContext('2d', { willReadFrequently: true })
      // Before its first picture nothing is drawn, and what's there is from the scene before.
      page.clearRect(0, 0, w, height)
      page.drawImage(this.el, 0, 0, w, height)
      const dots = page.getImageData(0, 0, w, height).data, rows = Array.from({ length: height }, (_, y) => Math.max(...dots.slice(y * w * 4, (y + 1) * w * 4).filter((x, i) => i % 4 < 3)))
      const found = barsOf(rows)
      // Too dark to tell, or not there yet, so the next moment has to do.
      if (found == null) { this.looked = 0; return false }
      // A dark frame looks as though it had more of them than there are.
      const old = this.bars
      this.bars = this.hasLooked ? Math.min(old, found) : found
      this.hasLooked = true
      return this.bars !== old
    } catch (e) { this.hasLooked = true; return false }
  }
  get time() { return this.el.currentTime - this.shift }
  close() {
    const { url } = this
    this.url = null
    this.isWanted = this.isReady = this.hasLooked = false
    this.bars = this.looked = 0
    this.el.pause()
    if (url) { URL.revokeObjectURL(url); this.el.removeAttribute('src'); this.el.load() }
  }
}
