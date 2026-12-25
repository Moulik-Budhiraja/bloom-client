// Reads subtitles straight out of a Matroska file. Its index says where each one is, so only a few bytes around the
// moment being watched are fetched. A server would first have to read the whole file, which takes minutes for a big film.
import { unzlibSync } from 'fflate'
import { app } from './app.js'
import { fileURL } from './session.js'
import { clean } from './subtitles.js'
import { PGS } from './pgs.js'

const ID = { segment: 0x18538067, seekHead: 0x114d9b74, seek: 0x4dbb, seekID: 0x53ab, seekPosition: 0x53ac, info: 0x1549a966, scale: 0x2ad7b1, tracks: 0x1654ae6b, track: 0xae, number: 0xd7, uid: 0x73c5, type: 0x83, codec: 0x86, encodings: 0x6d80, encoding: 0x6240, compression: 0x5034, algorithm: 0x4254, settings: 0x4255, encodingScope: 0x5032, cues: 0x1c53bb6b, cue: 0xbb, cueTime: 0xb3, cueTrack: 0xb7, cueTrackNumber: 0xf7, cueCluster: 0xf1, cueRelative: 0xf0, cueDuration: 0xb2, cluster: 0x1f43b675, clusterTime: 0xe7, simpleBlock: 0xa3, group: 0xa0, block: 0xa1, duration: 0x9b }

/** Reads one element's name and size. Gives null when there aren't enough bytes. */
export function element(bytes, at) {
  const first = bytes[at]
  if (first === undefined || first === 0) return null
  let idLength = 1
  while (!(first & (0x80 >> (idLength - 1)))) idLength++
  let id = 0
  if (idLength > 4 || at + idLength >= bytes.length) return null
  for (let i = 0; i < idLength; i++) id = id * 256 + bytes[at + i]
  const lead = bytes[at + idLength]
  if (!lead) return null
  let length = 1
  while (!(lead & (0x80 >> (length - 1)))) length++
  if (at + idLength + length > bytes.length) return null
  let size = lead & (0xff >> length), isUnknown = size === (0xff >> length)
  for (let i = 1; i < length; i++) { const b = bytes[at + idLength + i]; if (b !== 0xff) isUnknown = false; size = size * 256 + b }
  return { id, start: at + idLength + length, size: isUnknown ? Infinity : size, head: idLength + length }
}
/** Goes through what's inside part of a file. */
export function* inside(bytes, from, to) {
  for (let at = from; at < to;) {
    const one = element(bytes, at)
    if (!one) return
    yield one
    at = one.start + one.size
  }
}
const number = (bytes, e) => { let n = 0; for (let i = 0; i < e.size; i++) n = n * 256 + bytes[e.start + i]; return n }
const words = (bytes) => new TextDecoder('utf-8').decode(bytes)
const join = (a, b) => { const all = new Uint8Array(a.length + b.length); all.set(a); all.set(b, a.length); return all }

/** The server couldn't be reached, or has trouble of its own and says so with a `status`. That's no word about what's in the file. */
export class Away extends Error { constructor(status) { super('The server can’t answer now'); this.status = status } }
/** Waits for an answer, but not for good: when the line goes, some never come. */
const within = (ms, promise) => new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Away()), ms)
  promise.then((x) => { clearTimeout(timer); resolve(x) }, () => { clearTimeout(timer); reject(new Away()) })
})

export class FileSubtitles {
  constructor(session, stream) {
    this.url = fileURL(app.client, session.item, session.source)
    // The number of the track among all the file's tracks. Files of subtitles next to the video come before or after them.
    this.place = session.source.MediaStreams.filter((x) => !x.IsExternal).findIndex((x) => x.Index === stream.Index)
    this.lines = []
    this.pages = []
    this.size = 0
    this.stops = new Set()
    this.isOpen = true
  }

  async fetch(from, length) {
    // Sets from before 2020 can't stop a request, but no other follows it.
    if (!this.isOpen) throw new Away()
    // It has ten seconds, and one more for every 20 KB.
    const stop = window.AbortController ? new AbortController() : null, ms = 10000 + length / 20
    if (stop) this.stops.add(stop)
    try {
      const answer = await within(ms, fetch(this.url, { headers: { Range: `bytes=${from}-${from + length - 1}` }, signal: stop ? stop.signal : undefined }))
      if (answer.status >= 500) throw new Away(answer.status)
      if (answer.status !== 206) throw Object.assign(new Error('This isn’t a part of the file'), { status: answer.status })
      const total = /\/(\d+)$/.exec(answer.headers.get('Content-Range') || '')
      if (total) this.size = Number(total[1])
      return new Uint8Array(await within(ms, answer.arrayBuffer()))
    } catch (e) { if (stop) stop.abort(); throw e } finally { this.stops.delete(stop) }
  }
  /** Everything in one of the big parts at the start or the end of the file. `known` is the start of it, which often has the part already. */
  async part(at, id, known) {
    // The index is the last thing in most files. Then it's fetched in one go.
    const left = this.size - at
    let bytes = at + 16 < known.length ? known.subarray(at) : await this.fetch(at, left > 0 && left < 4000000 ? left : 65536)
    const head = element(bytes, 0)
    if (!head || head.id !== id || head.size > 40000000) throw new Error('The file’s index can’t be read')
    if (head.head + head.size > bytes.length) bytes = join(bytes, await this.fetch(at + bytes.length, head.head + head.size - bytes.length))
    return { bytes, from: head.start, to: head.start + head.size }
  }

  /** Reads the index, once. Says whether this track is in it. */
  open() { if (!this.opened) this.opened = this.look(); return this.opened }
  async look() {
    const bytes = await this.fetch(0, 65536), places = {}
    let scale = 1000000, segment = null
    for (const e of inside(bytes, 0, bytes.length)) if (e.id === ID.segment) { segment = e; break }
    if (!segment) return false
    this.base = segment.start
    for (const e of inside(bytes, segment.start, bytes.length)) {
      if (!places[e.id]) places[e.id] = e.start - e.head
      if (e.id === ID.cluster) break
      if (e.id !== ID.seekHead || e.start + e.size > bytes.length) continue
      for (const seek of inside(bytes, e.start, e.start + e.size)) {
        let id = 0, position = -1
        for (const x of inside(bytes, seek.start, seek.start + seek.size)) { if (x.id === ID.seekID) id = number(bytes, x); if (x.id === ID.seekPosition) position = number(bytes, x) }
        if (position >= 0 && !places[id]) places[id] = this.base + position
      }
    }
    if (!places[ID.tracks] || !places[ID.cues]) return false
    if (places[ID.info]) { const info = await this.part(places[ID.info], ID.info, bytes); for (const x of inside(info.bytes, info.from, info.to)) if (x.id === ID.scale) scale = number(info.bytes, x) }
    this.tick = scale / 1e9
    const tracks = await this.part(places[ID.tracks], ID.tracks, bytes), list = Array.from(inside(tracks.bytes, tracks.from, tracks.to)).filter((x) => x.id === ID.track).map((x) => this.track(tracks.bytes, x))
    const track = list[this.place]
    if (!track || track.type !== 17 || track.isEncrypted) return false
    this.info = track
    if (/^S_HDMV\/PGS/.test(track.codec)) this.isPictures = true
    else if (!/^S_TEXT\/(UTF8|ASS|SSA)|^S_ASS|^S_SSA/.test(track.codec)) return false
    const cues = await this.part(places[ID.cues], ID.cues, bytes)
    this.cues = await this.index(cues, track.number)
    return this.cues.length > 0 && this.isOpen
  }

  track(bytes, e) {
    const info = { number: 0, type: 0, codec: '', isZipped: false, prefix: null }
    for (const x of inside(bytes, e.start, e.start + e.size)) {
      if (x.id === ID.number) info.number = number(bytes, x)
      if (x.id === ID.type) info.type = number(bytes, x)
      if (x.id === ID.codec) info.codec = words(bytes.subarray(x.start, x.start + x.size)).replace(/\0/g, '')
      if (x.id !== ID.encodings) continue
      for (const encoding of inside(bytes, x.start, x.start + x.size)) for (const y of inside(bytes, encoding.start, encoding.start + encoding.size)) {
        if (y.id === 0x5035) info.isEncrypted = true
        if (y.id !== ID.compression) continue
        info.isZipped = true
        for (const z of inside(bytes, y.start, y.start + y.size)) {
          if (z.id === ID.algorithm && number(bytes, z) === 3) info.isZipped = false
          if (z.id === ID.settings) info.prefix = bytes.slice(z.start, z.start + z.size)
        }
      }
    }
    if (info.isZipped) info.prefix = null
    return info
  }

  /** Where each of a track's subtitles is: `{ time, duration, cluster, relative }`. */
  async index({ bytes, from, to }, wanted) {
    const list = []
    let count = 0, began = Date.now()
    for (const cue of inside(bytes, from, to)) {
      // With many tracks this takes older sets a second or more, so buttons pressed meanwhile are heard in between.
      if (++count % 200 === 0 && Date.now() - began > 40) { await new Promise((resolve) => setTimeout(resolve, 0)); if (!this.isOpen) return []; began = Date.now() }
      if (cue.id !== ID.cue) continue
      let time = 0
      for (const x of inside(bytes, cue.start, cue.start + cue.size)) {
        if (x.id === ID.cueTime) time = number(bytes, x) * this.tick
        if (x.id !== ID.cueTrack) continue
        const found = { time, duration: 0, cluster: -1, relative: -1 }
        let track = 0
        for (const y of inside(bytes, x.start, x.start + x.size)) {
          if (y.id === ID.cueTrackNumber) track = number(bytes, y)
          if (y.id === ID.cueCluster) found.cluster = number(bytes, y)
          if (y.id === ID.cueRelative) found.relative = number(bytes, y)
          if (y.id === ID.cueDuration) found.duration = number(bytes, y) * this.tick
        }
        if (track === wanted && found.cluster >= 0 && found.relative >= 0) list.push(found)
      }
    }
    return list.sort((a, b) => a.time - b.time)
  }

  /** Fetches what's shown from a bit before a moment until a minute and a half after it. */
  near(time) {
    if (this.isBusy || !this.isOpen || Date.now() < this.restsUntil) return
    // Pictures build on each other, so they start further back.
    const back = this.isPictures ? 20 : 12
    // What's on screen now comes first, and then the nearest.
    const last = this.cues.filter((x) => x.time <= time).pop(), away = (x) => (x === last || (x.time <= time && x.time + x.duration > time) ? 0 : Math.abs(x.time - time)), batch = this.cues.filter((x) => !x.isDone && x.time >= time - back && x.time <= time + 90).sort((a, b) => away(a) - away(b)).slice(0, 6)
    if (!batch.length) return
    this.isBusy = true
    Promise.all(batch.map((cue) => this.read(cue).then(() => { cue.isDone = true }, (e) => {
      // Without a line it's asked for again in a second, and in ten when the server says there's no such file. What's wrong in the file stays wrong.
      if (e instanceof Away) this.restsUntil = Date.now() + 1000
      else if (e.status) this.restsUntil = Date.now() + 10000
      else { cue.misses = (cue.misses || 0) + 1; if (cue.misses > 2) cue.isDone = true }
    }))).then(() => {
      this.isBusy = false
      if (!this.isPictures) this.keep(time - 300, Infinity)
    })
  }
  /** Only what's near is kept. The rest is fetched again when someone goes back to it. */
  keep(from, to) {
    this.lines = this.lines.filter((x) => x.start > from && x.start < to)
    this.pages = this.pages.filter((x) => x.time > from && x.time < to)
    for (const cue of this.cues) if (cue.time <= from || cue.time >= to) cue.isDone = false
  }

  async read(cue) {
    const at = this.base + cue.cluster
    this.heads = this.heads || {}
    if (!this.heads[cue.cluster]) {
      this.heads[cue.cluster] = this.fetch(at, 64).then((bytes) => { const head = element(bytes, 0); if (!head || head.id !== ID.cluster) throw new Error('Not a cluster'); return head.head })
      this.heads[cue.cluster].catch(() => { delete this.heads[cue.cluster] })
    }
    const start = at + (await this.heads[cue.cluster]) + cue.relative
    let bytes = await this.fetch(start, this.isPictures ? 49152 : 2048)
    const outer = element(bytes, 0)
    if (!outer || (outer.id !== ID.group && outer.id !== ID.simpleBlock)) throw new Error('Not a block')
    if (outer.start + outer.size > bytes.length) bytes = await this.fetch(start, outer.start + outer.size)
    let block = outer, duration = cue.duration
    if (outer.id === ID.group) for (const x of inside(bytes, outer.start, outer.start + outer.size)) { if (x.id === ID.block) block = x; if (x.id === ID.duration) duration = number(bytes, x) * this.tick }
    // The number of the track, the time and the flags come first.
    let head = 1
    while (!(bytes[block.start] & (0x80 >> (head - 1)))) head++
    let data = bytes.subarray(block.start + head + 3, block.start + block.size)
    if (this.info.isZipped) data = unzlibSync(data)
    else if (this.info.prefix) data = join(this.info.prefix, data)
    if (!this.isOpen) return
    if (this.isPictures) { this.pages.push({ time: cue.time, data }); this.pages.sort((a, b) => a.time - b.time); this.version = (this.version || 0) + 1; return }
    let line = words(data)
    // An ASS line has eight fields before its text.
    if (!/UTF8/.test(this.info.codec)) line = line.split(',').slice(8).join(',')
    const shown = clean(line)
    if (shown) { this.lines.push({ start: cue.time, end: cue.time + (duration || 4), words: shown }); this.lines.sort((a, b) => a.start - b.start) }
  }

  /** The picture that belongs to a moment, or null. */
  pictureAt(time) {
    let last = -1
    for (let i = 0; i < this.pages.length && this.pages[i].time <= time; i++) last = i
    if (last < 0) return null
    const page = this.pages[last]
    // What came before it may still be on its way.
    if (page.picture !== undefined && page.version === this.version) return page.picture
    let first = last
    while (first > 0 && !PGS.isStart(this.pages[first].data)) first--
    const pgs = new PGS()
    let picture = null
    for (let i = first; i <= last; i++) picture = pgs.read(this.pages[i].data)
    page.version = this.version
    if (page.picture === undefined || !same(page.picture, picture)) page.picture = picture
    // What's on screen can be older than that, and so can what it builds on.
    if (this.pages.length > 200) this.keep(Math.min(time - 110, this.pages[first].time - 1), time + 110)
    return page.picture
  }
  close() { this.isOpen = false; this.stops.forEach((x) => x.abort()); this.lines = []; this.pages = [] }
}
const same = (a, b) => (!a && !b) || (!!a && !!b && a.parts.length === b.parts.length && a.parts.every((x, i) => x.x === b.parts[i].x && x.y === b.parts[i].y && x.pixels.length === b.parts[i].pixels.length))
