// Audio can keep going while the library is on screen. It shares the TV's decoder with video.
import { app, changed } from './app.js'
import { TICKS } from './api.js'
import { prefs } from './preferences.js'
import { report, startOf } from './session.js'
import { accountKey, read, write } from './store.js'
import { seconds } from './text.js'

export const canListen = () => typeof Audio !== 'undefined'
export const isTrack = (x) => x.Type === 'Audio' || x.Type === 'AudioBook' || (x.MediaType === 'Audio' && !x.IsFolder && !['Playlist', 'MusicAlbum', 'MusicArtist', 'MusicGenre'].includes(x.Type))
const observers = new Set()
export function watchAudio(update) {
  observers.add(update)
  update()
  return () => observers.delete(update)
}
function notify() { observers.forEach((update) => update()) }

// A TV that can't decode the original can still play an MP3 stream over HTTP.
// Unlike an HLS stream, that stream starts at zero even on a seek into the book.
async function sourceFor(client, item, start, convert, audio) {
  const limit = prefs.musicBitrate || 1000000000
  const formats = [['mp3', 'mp3', 'audio/mpeg'], ['mp4,m4a,m4b', 'aac', 'audio/mp4; codecs="mp4a.40.2"'], ['flac', 'flac', 'audio/flac'], ['ogg,oga,opus', 'opus', 'audio/ogg; codecs="opus"'], ['ogg,oga', 'vorbis', 'audio/ogg; codecs="vorbis"'], ['wav', 'pcm_s16le', 'audio/wav']]
  const info = await client.playbackInfo(item.Id, {
    UserId: client.user, MaxStreamingBitrate: limit, StartTimeTicks: Math.round(start * TICKS),
    EnableDirectPlay: !convert, EnableDirectStream: false, EnableTranscoding: true, AllowAudioStreamCopy: false,
    DeviceProfile: {
      Name: 'Bloom', MaxStreamingBitrate: limit, MaxStaticBitrate: limit, MusicStreamingTranscodingBitrate: prefs.musicBitrate || 320000,
      DirectPlayProfiles: formats.filter(([, , type]) => !audio.canPlayType || audio.canPlayType(type)).map(([Container, AudioCodec]) => ({ Type: 'Audio', Container, AudioCodec })),
      TranscodingProfiles: [{ Type: 'Audio', Container: 'mp3', AudioCodec: 'mp3', Protocol: 'http', Context: 'Streaming', MaxAudioChannels: '2' }],
    },
  })
  const source = info.MediaSources && info.MediaSources[0], id = info.PlaySessionId
  if (info.ErrorCode || !source) throw new Error(info.ErrorCode === 'NotAllowed' ? 'You don’t have permission to play this.' : 'The server can’t play this.')
  const isDirect = !convert && !!source.SupportsDirectPlay
  if (!isDirect && !source.TranscodingUrl) throw new Error('The server can’t stream this.')
  const ending = source.Container ? '.' + source.Container.split(',')[0] : ''
  const url = isDirect ? client.url(`/Audio/${item.Id}/stream${ending}`, { static: true, mediaSourceId: source.Id, tag: source.ETag, playSessionId: id, deviceId: client.deviceId, ApiKey: client.token }) : client.base + source.TranscodingUrl
  return { item, source, id, url, isDirect, method: isDirect ? 'DirectPlay' : 'Transcode', length: seconds(source) || seconds(item) }
}

export function shuffle(list) {
  for (let i = list.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1)), had = list[i]
    list[i] = list[j]
    list[j] = had
  }
  return list
}

// The same track may occur several times in a playlist, each its own place in the queue.
let serial = 0
const entries = (items) => items.filter(isTrack).map((item) => ({ Id: String(++serial), item }))

export class Listener {
  constructor(items, at, shuffled, from, offline) {
    if (app.listener) app.listener.leave()
    app.listener = this
    this.client = app.client
    this.queue = entries(items)
    if (offline) this.queue[at].offline = offline
    if (shuffled) { this.original = this.queue.slice(); shuffle(this.queue) }
    this.repeat = 0
    this.speedKey = `speed ${accountKey(app.account)}`
    this.rate = (prefs.rememberSpeed && read(this.speedKey)) || 1
    this.begin(shuffled ? 0 : at, from)
    this.timer = setInterval(() => { if (!this.isPaused) this.tellSoon() }, 10000)
  }
  get item() { return this.queue[this.at].item }
  get offline() { return this.queue[this.at].offline }
  get after() { return this.queue[this.at + 1] || (this.repeat === 1 && this.queue[0]) }
  get now() { return this.isOpening || !this.audio ? this.start : this.offset + (this.audio.currentTime || 0) }
  get length() { return (this.session && this.session.length) || seconds(this.full) || (this.audio && Number.isFinite(this.audio.duration) ? this.audio.duration : 0) }
  get current() { return app.listener === this && app.client === this.client }
  begin(at, from) {
    if (!this.current || !this.queue[at]) return
    this.release()
    this.at = at
    const mine = this.queue[at], { item } = mine
    this.full = item
    this.lyrics = []
    this.isPaused = false
    const book = item.Type === 'AudioBook'
    this.start = from == null ? (book ? startOf(item) : 0) : from
    this.open(this.start)
    if (this.offline) return
    this.client.item(item.Id).then((full) => {
      if (!full || !this.current || this.queue[this.at] !== mine) return
      this.full = mine.item = full
      notify()
    }, () => {})
    if (!book && this.client.isModern && item.HasLyrics !== false) {
      this.client.get(`/Audio/${item.Id}/Lyrics`).then((answer) => {
        if (!this.current || this.queue[this.at] !== mine) return
        this.lyrics = (answer && answer.Lyrics) || []
        notify()
      }, () => {})
    }
  }
  async open(start, convert = false) {
    this.release()
    this.start = start
    this.isOpening = true
    this.problem = ''
    const sound = this.audio = new Audio(), mine = () => this.current && this.audio === sound
    notify()
    try {
      const session = this.offline ? { url: this.offline.url, isDirect: true, length: seconds(this.item) } : await sourceFor(this.client, this.item, start, convert, sound)
      if (!mine()) return
      this.session = session
      this.offset = session.isDirect ? 0 : start
      sound.onloadedmetadata = () => {
        if (!mine()) return
        if (session.isDirect && start) {
          try { sound.currentTime = start } catch (e) { sound.onerror(); return }
        }
        this.isOpening = false
        this.speed(this.rate)
      }
      sound.onplaying = () => {
        if (!mine()) return
        if (this.isPaused || document.hidden) { this.toggle(false); return }
        if (!this.started) { this.started = true; this.report('start') }
        notify()
      }
      sound.onended = () => {
        if (!mine()) return
        if (this.offline) { this.offline.onProgress(this.now, true); this.started = false }
        this.next(true)
      }
      sound.onerror = () => {
        if (!mine()) return
        if (session.isDirect && !this.offline) this.open(this.now, true)
        else this.failed('This TV couldn’t play the audio.')
      }
      sound.src = session.url
      if (this.isPaused) sound.load()
      else this.resume()
    } catch (e) { if (mine()) this.failed(e.message) }
  }
  failed(message) {
    this.start = this.now
    this.release()
    this.isOpening = false
    this.isPaused = true
    this.problem = message
    notify()
  }
  resume() {
    const sound = this.audio
    Promise.resolve(sound.play()).catch((error) => {
      if (this.audio !== sound || this.isPaused || error.name === 'AbortError') return
      if (error.name === 'NotSupportedError') sound.onerror()
      else this.failed('Couldn’t start. Press Play to try again.')
    })
  }
  toggle(on = this.isPaused) {
    if (!this.current) return
    this.isPaused = !on
    if (on && !this.audio) return this.open(this.start)
    if (on && this.session) this.resume()
    else if (!on && this.audio) this.audio.pause()
    this.tellSoon()
    notify()
  }
  seek(to) {
    if (!this.current || !Number.isFinite(to)) return
    const at = Math.max(0, Math.min(to, this.length || Infinity))
    if (this.isOpening || !this.session || !this.session.isDirect) return this.open(at, !!this.offset)
    try { this.audio.currentTime = at } catch (e) { return this.audio.onerror() }
    this.tellSoon()
  }
  speed(rate, manual = false) {
    if (!this.audio) return
    try { this.audio.playbackRate = rate; this.rate = this.audio.playbackRate || 1 } catch (e) { this.rate = 1 }
    if (manual && prefs.rememberSpeed && this.rate === rate) write(this.speedKey, rate)
    this.tellSoon()
    notify()
  }
  sleep(minutes) {
    clearTimeout(this.sleepTimer)
    this.minutes = minutes
    if (minutes > 0) this.sleepTimer = setTimeout(() => { this.minutes = 0; this.toggle(false) }, minutes * 60000)
    notify()
  }
  next(ended = false) {
    if (ended && this.minutes === -1) { this.minutes = 0; this.toggle(false); return }
    if (ended && this.repeat === 2) this.begin(this.at, 0)
    else if (this.after) this.begin((this.at + 1) % this.queue.length, 0)
    else if (ended) this.leave()
  }
  previous() { if (this.at === 0 || this.now > 3) this.seek(0); else this.begin(this.at - 1, 0) }
  enqueue(items, next) {
    const more = entries(items)
    this.queue.splice(next ? this.at + 1 : this.queue.length, 0, ...more)
    if (this.original) this.original.push(...more)
    notify()
  }
  remove(entry) {
    if (!this.current || this.queue[this.at] === entry || !this.queue.includes(entry)) return
    const current = this.queue[this.at]
    this.queue = this.queue.filter((x) => x !== entry)
    if (this.original) this.original = this.original.filter((x) => x !== entry)
    this.at = this.queue.indexOf(current)
    if (entry.offline) entry.offline.release()
    notify()
  }
  move(entry, to) {
    if (!this.current || !this.queue.includes(entry)) return
    const current = this.queue[this.at]
    this.queue.splice(this.queue.indexOf(entry), 1)
    this.queue.splice(to, 0, entry)
    this.at = this.queue.indexOf(current)
    notify()
  }
  clearUpcoming() {
    const removed = new Set(this.queue.splice(this.at + 1))
    if (this.original) this.original = this.original.filter((x) => !removed.has(x))
    for (const entry of removed) if (entry.offline) entry.offline.release()
    notify()
  }
  shuffle() {
    const current = this.queue[this.at]
    if (this.original) { this.queue = this.original; this.original = null }
    else { this.original = this.queue; this.queue = [current].concat(shuffle(this.queue.filter((x) => x !== current))) }
    this.at = this.queue.indexOf(current)
    notify()
  }
  key(key, count) {
    if (key === 'forward' || key === 'rewind') return this.seek(this.now + (key === 'forward' ? prefs.skipForward : -prefs.skipBack))
    if (count) return
    if (key === 'stop') this.leave()
    else if (key === 'next') this.next()
    else if (key === 'previous') this.previous()
    else this.toggle(key === 'playpause' ? undefined : key === 'play')
  }
  report(kind) {
    if (this.offline) { this.offline.onProgress(this.now); return }
    this.session.speed = this.rate
    this.session.repeat = ['RepeatNone', 'RepeatAll', 'RepeatOne'][this.repeat]
    if (this.client === app.client) report(this.session, kind, { time: this.now, isPaused: this.isPaused })
  }
  tellSoon() { if (this.started) this.report('progress') }
  release() {
    if (this.started) { this.report('stop'); this.started = false }
    const sound = this.audio
    this.audio = this.session = null
    if (sound) { sound.pause(); sound.removeAttribute('src'); sound.load() }
  }
  leave() {
    if (this.isGone) return
    this.isGone = true
    clearInterval(this.timer)
    clearTimeout(this.sleepTimer)
    this.release()
    for (const entry of this.queue) if (entry.offline) entry.offline.release()
    if (app.listener === this) app.listener = null
    changed()
    notify()
  }
}

document.addEventListener('visibilitychange', () => { if (document.hidden && app.listener) app.listener.toggle(false) })
