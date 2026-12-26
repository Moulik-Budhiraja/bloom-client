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
const number = (bytes, e) => numberAt(bytes, e.start, e.size)
const words = (bytes) => new TextDecoder('utf-8').decode(bytes)
const join = (a, b) => { const all = new Uint8Array(a.length + b.length); all.set(a); all.set(b, a.length); return all }

// The index of a film with thirty tracks has 40,000 entries. Making something for each takes older sets most of a second, so what goes through them only works with numbers.

/** How much is in the element whose size is written here. It starts at `begin`. */
function sizeAt(bytes, at) {
  const lead = bytes[at]
  let length = 1
  while (length < 8 && !(lead & (0x80 >> (length - 1)))) length++
  let size = lead & (0xff >> length)
  for (let i = 1; i < length; i++) size = size * 256 + bytes[at + i]
  begin = at + length
  return size
}
let begin = 0
function numberAt(bytes, at, size) { let n = 0; for (let i = 0; i < size; i++) n = n * 256 + bytes[at + i]; return n }
/** At the beginning the index header gives the offset. In the middle look for three entries in a row. */
function firstCue(bytes, atStart) {
  if (atStart) {
    const head = element(bytes, 0)
    return head && head.id === ID.cues ? head.start : -1
  }
  for (let i = 0; i < bytes.length; i++) {
    let at = i, count = 0
    while (count < 3 && bytes[at] === ID.cue) { const size = sizeAt(bytes, at + 1); if (bytes[begin] !== ID.cueTime) break; at = begin + size; count++ }
    if (count === 3) return i
  }
  return -1
}
/** Goes through the entries from a place on. Gives where the subtitles of one track are, as `{ time, duration, cluster, relative }`, the times of the first and the last entry, and where the last whole one ends. */
function scan(bytes, at, wanted, tick) {
  const cues = []
  let first = Infinity, last = 0, one = 0, isShared = false, isMixed = false, isEnd = false
  while (at < bytes.length) {
    const isCue = bytes[at] === ID.cue
    // There can be empty room between them, or a checksum.
    if (!isCue && bytes[at] !== 0xec && bytes[at] !== 0xbf) { isEnd = true; break }
    const size = sizeAt(bytes, at + 1), end = begin + size
    if (!(end <= bytes.length)) break
    let time = 0
    for (let i = begin; isCue && i < end;) {
      const id = bytes[i], length = sizeAt(bytes, i + 1), start = begin
      if (id === ID.cueTime) {
        time = numberAt(bytes, start, length) * tick
        if (time < last - 5) isMixed = true
        first = Math.min(first, time); last = Math.max(last, time)
      }
      if (id === ID.cueTrack) {
        let track = 0, cluster = -1, relative = -1, duration = 0
        for (let k = start; k < start + length;) {
          const name = bytes[k], n = sizeAt(bytes, k + (name < 0x80 ? 2 : 1)), from = begin
          if (name === ID.cueTrackNumber) { track = numberAt(bytes, from, n); if (one && track !== one) isShared = true; one = track; if (track !== wanted) break }
          if (name === ID.cueCluster) cluster = numberAt(bytes, from, n)
          if (name === ID.cueRelative) relative = numberAt(bytes, from, n)
          if (name === ID.cueDuration) duration = numberAt(bytes, from, n) * tick
          k = from + n
        }
        if (track === wanted && cluster >= 0 && relative >= 0) cues.push({ time, duration, cluster, relative })
      }
      i = start + length
    }
    at = end
  }
  return { cues, first, last, to: at, isShared, isMixed, isEnd }
}
/** How much of a long index is fetched at a time. */
const PIECE = 131072

/** The server couldn't be reached, or has trouble of its own and says so with a `status`. That's no word about what's in the file. */
export class Away extends Error { constructor(status) { super('The server can’t answer now'); this.status = status } }
/** Waits for an answer, but not for good: when the line goes, some never come. */
const within = (ms, promise) => new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Away()), ms)
  promise.then((x) => { clearTimeout(timer); resolve(x) }, () => { clearTimeout(timer); reject(new Away()) })
})

export class FileSubtitles {
  constructor(session, stream) {
    this.session = session
    this.url = fileURL(app.client, session.item, session.source)
    // The number of the track among all the file's tracks. Files of subtitles next to the video come before or after them.
    this.place = session.source.MediaStreams.filter((x) => !x.IsExternal).findIndex((x) => x.Index === stream.Index)
    // What the index has for this track around the moment being watched. Once it's read, there's a `line` or a `page` with it.
    this.cues = []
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
  async whole(at, id, known) {
    // The index is the last thing in most files. Then it's fetched in one go.
    const left = this.size - at
    let bytes = at + 16 < known.length ? known.subarray(at) : await this.fetch(at, left > 0 && left < 4000000 ? left : 65536)
    const head = element(bytes, 0)
    if (!head || head.id !== id || head.size > 40000000) throw new Error('The file’s index can’t be read')
    if (head.head + head.size > bytes.length) bytes = join(bytes, await this.fetch(at + bytes.length, head.head + head.size - bytes.length))
    return { bytes, from: head.start, to: head.start + head.size }
  }

  /** What there is to know about the file itself: its tracks, and where the index is. */
  async start() {
    const bytes = await this.fetch(0, 65536), places = {}
    let scale = 1000000, segment = null
    for (const e of inside(bytes, 0, bytes.length)) if (e.id === ID.segment) { segment = e; break }
    if (!segment) return null
    const base = segment.start
    for (const e of inside(bytes, base, bytes.length)) {
      if (!places[e.id]) places[e.id] = e.start - e.head
      if (e.id === ID.cluster) break
      if (e.id !== ID.seekHead || e.start + e.size > bytes.length) continue
      for (const seek of inside(bytes, e.start, e.start + e.size)) {
        let id = 0, position = -1
        for (const x of inside(bytes, seek.start, seek.start + seek.size)) { if (x.id === ID.seekID) id = number(bytes, x); if (x.id === ID.seekPosition) position = number(bytes, x) }
        if (position >= 0 && !places[id]) places[id] = base + position
      }
    }
    if (!places[ID.tracks] || !places[ID.cues]) return null
    if (places[ID.info]) { const info = await this.whole(places[ID.info], ID.info, bytes); for (const x of inside(info.bytes, info.from, info.to)) if (x.id === ID.scale) scale = number(info.bytes, x) }
    const list = await this.whole(places[ID.tracks], ID.tracks, bytes), tracks = Array.from(inside(list.bytes, list.from, list.to)).filter((x) => x.id === ID.track).map((x) => this.track(list.bytes, x))
    // The index ends no later than where the next part begins, or the file ends.
    const from = places[ID.cues], head = element(bytes, from), to = head ? head.start + head.size : Object.keys(places).reduce((end, id) => (places[id] > from ? Math.min(end, places[id]) : end), this.size)
    return { base, tick: scale / 1e9, tracks, from, to }
  }

  /** Reads the start of the file and the index around a moment, once. Says whether this kind of track can be read. */
  look(time) { if (!this.looked) this.looked = this.find(time); return this.looked }
  async find(time) {
    const { session } = this
    // Another track of the same film needs neither again.
    const file = this.file = session.file || (session.file = await this.start())
    if (!file) return false
    const track = file.tracks[this.place]
    if (!track || track.type !== 17 || track.isEncrypted) return false
    this.info = track
    if (/^S_HDMV\/PGS/.test(track.codec)) this.isPictures = true
    else if (!/^S_TEXT\/(UTF8|ASS|SSA)|^S_ASS|^S_SSA/.test(track.codec)) return false
    this.part = session.part
    if (this.part) this.part.pieces.forEach((x) => this.add(scan(x, 0, track.number, file.tick).cues))
    await this.reach(time)
    return true
  }
  /** Says whether this track is in the index. */
  async open(time) {
    if (!(await this.look(time))) return false
    // It may only have the odd line, or not be there at all.
    if (!this.cues.length && !this.part.isAll) await this.all()
    return this.cues.length > 0 && this.isOpen
  }

  /** Gets the index around a moment. It's in the order of time and has all tracks, so of a long one a piece or two will do. */
  async reach(time) {
    const { file } = this, from = Math.max(0, time - 30), room = file.to - file.from - PIECE, { length } = this.session
    let at = from / length * (room + PIECE) - PIECE / 4
    for (let tries = 0; tries < 6 && !this.covers(from, time + 90); tries++) {
      if (!length || room < PIECE || room > 40000000 || file.isMixed) return this.all()
      const old = this.covers(from, from) ? this.part : null, start = old ? old.end : Math.round(file.from + Math.max(0, Math.min(room, at)))
      const bytes = await this.fetch(start, Math.min(PIECE, file.to - start)), skip = old ? 0 : firstCue(bytes, start === file.from), found = scan(bytes, Math.max(0, skip), this.info.number, file.tick)
      if (skip < 0 || found.to === skip || found.isMixed || (old ? found.first < old.last - 5 : !found.isShared)) { file.isMixed = true; continue }
      const piece = bytes.subarray(skip, found.to), rate = piece.length / (found.last - found.first || 1)
      this.add(found.cues, !old)
      this.part = this.session.part = { pieces: old ? old.pieces.concat([piece]) : [piece], start: old ? old.start : start + skip, first: old ? old.first : start === file.from ? 0 : found.first, last: found.isEnd || start + found.to >= file.to ? Infinity : found.last, end: start + found.to }
      // More is said in some parts of a film than in others.
      at = start - file.from - PIECE / 4 + (from > found.last ? PIECE + (from - found.last) * rate : (from - found.first) * rate)
    }
    if (!this.covers(from, time + 90)) return this.all()
    // Other tracks can fill the whole piece while an earlier picture is still on screen.
    for (let tries = 0; this.needsEarlier(time); tries++) {
      if (this.wanted != null && this.wanted !== time && !this.covers(this.wanted, this.wanted)) return
      const part = this.part, start = Math.max(file.from, part.start - PIECE)
      if (tries === 6 || start >= part.start) return this.all()
      // The right edge is already a cue boundary.
      const bytes = await this.fetch(start, part.start - start), skip = firstCue(bytes, start === file.from)
      if (skip < 0) return this.all()
      const found = scan(bytes, skip, this.info.number, file.tick)
      if (found.to !== part.start - start || found.isMixed || found.last > part.first + 5) return this.all()
      this.add(found.cues)
      this.part = this.session.part = { ...part, pieces: [bytes.subarray(skip), ...part.pieces], start: start + skip, first: start === file.from ? 0 : found.first }
    }
  }
  /** A picture lasts until replaced, and a change of position or colour can use an object from an earlier page. */
  needsEarlier(time, first) {
    if (!this.isPictures || this.part.first === 0) return false
    const cue = this.cues[0]
    if (!cue || cue.time > time) return true
    return cue.page && !PGS.isStart(cue.page) && (first === undefined ? this.first(this.last(time)) : first) === 0
  }
  async all() {
    const { bytes, from, to } = await this.whole(this.file.from, ID.cues, []), piece = bytes.subarray(from, to)
    this.add(scan(piece, 0, this.info.number, this.file.tick).cues, true)
    this.part = this.session.part = { pieces: [piece], first: 0, last: Infinity, isAll: true }
  }
  covers(from, to) { return !!this.part && this.part.first <= from && this.part.last >= to }
  /** Puts in where more subtitles are, or with `isNew` where all of them are. Those that have been read stay as they are, so nothing goes from the screen. */
  add(cues, isNew) {
    const place = (x) => `${x.cluster} ${x.relative}`, read = {}
    if (isNew) { for (const x of this.cues) if (x.isDone) read[place(x)] = x; this.cues = [] }
    this.cues = this.cues.concat(cues.map((x) => read[place(x)] || x)).sort((a, b) => a.time - b.time)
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

  /** Fetches what's shown from a bit before a moment until a minute and a half after it. */
  near(time) {
    this.wanted = time
    if (this.isBusy || !this.isOpen || Date.now() < this.restsUntil) return
    if ((!this.covers(Math.max(0, time - 30), time + 90) || this.needsEarlier(time)) && !(Date.now() < this.reachesAfter)) {
      this.isBusy = true
      // Whatever went wrong, it's asked for again: in a second without a line, and otherwise in ten, with what's known already until then. By now the film may be somewhere else.
      this.reach(time).catch((e) => { if (e instanceof Away) this.restsUntil = Date.now() + 1000; else this.reachesAfter = Date.now() + 10000 }).then(() => { this.isBusy = false; this.near(this.wanted) })
      return
    }
    if (!this.covers(time, time)) return
    // Pictures can build on the ones before, back to one that stands by itself.
    const now = this.last(time), from = this.isPictures ? (now < 0 ? time : this.cues[this.first(now)].time) : time - 12
    // What's on screen now comes first, and then the nearest.
    const isOn = (x) => x.time <= time && (x === this.cues[now] || this.isPictures || x.time + x.duration > time), away = (x) => (isOn(x) ? 0 : Math.abs(x.time - time)), batch = this.cues.filter((x) => !x.isDone && x.time >= from && x.time <= time + 90).sort((a, b) => away(a) - away(b)).slice(0, 6)
    if (!batch.length) return
    this.isBusy = true
    Promise.all(batch.map((cue) => this.read(cue, cue.time <= time).then(() => { cue.isDone = true }, (e) => {
      // Without a line it's asked for again in a second, and in ten when the server says there's no such file. What's wrong in the file stays wrong.
      if (e instanceof Away) this.restsUntil = Date.now() + 1000
      else if (e.status) this.restsUntil = Date.now() + 10000
      else { cue.misses = (cue.misses || 0) + 1; if (cue.misses > 2) cue.isDone = true }
    }))).then(() => {
      this.isBusy = false
      // Only what's near is kept. The rest is fetched again when someone goes back to it.
      for (const cue of this.cues) if (cue.isDone && (cue.time < Math.min(from, time - 300) || cue.time > time + 300)) { cue.isDone = false; cue.line = cue.page = null }
    })
  }
  /** The place of the last one that began by a moment, or -1. */
  last(time) { let i = this.cues.length - 1; while (i >= 0 && this.cues[i].time > time) i--; return i }
  /** The place of the page that the one at `i` builds on, as far as they've been read. */
  first(i) { while (i > 0 && this.cues[i].page && !PGS.isStart(this.cues[i].page)) i--; return i }

  /** `isDue` is for what's on screen already. */
  async read(cue, isDue) {
    // The index doesn't say how long the head of a cluster is, but it's 5 to 12 bytes. So the block begins at one of the first eight places in what comes.
    const cluster = this.file.base + cue.cluster, at = cluster + cue.relative + 5
    // Half of the pages only clear the screen, which takes a few bytes.
    let bytes = await this.fetch(at, this.isPictures && isDue ? 49152 : 2048)
    const places = [0, 1, 2, 3, 4, 5, 6, 7].filter((x) => this.isBlock(bytes, x))
    if (!places.length) throw new Error('Not a block')
    // Now and then what's before it looks like one too. Then the cluster has to say.
    const start = places.length > 1 ? element(await this.fetch(cluster, 64), 0).head - 5 : places[0]
    const outer = element(bytes, start), end = outer.start + outer.size
    if (end > bytes.length) bytes = join(bytes, await this.fetch(at + bytes.length, end - bytes.length))
    let block = outer, duration = cue.duration
    if (outer.id === ID.group) for (const x of inside(bytes, outer.start, end)) { if (x.id === ID.block) block = x; if (x.id === ID.duration) duration = number(bytes, x) * this.file.tick }
    // The number of the track, the time and the flags come first.
    sizeAt(bytes, block.start)
    let data = bytes.subarray(begin + 3, block.start + block.size)
    if (this.info.isZipped) data = unzlibSync(data)
    else if (this.info.prefix) data = join(this.info.prefix, data)
    if (this.isPictures) { cue.page = data.slice(); return }
    let line = words(data)
    // An ASS line has eight fields before its text.
    if (!/UTF8/.test(this.info.codec)) line = line.split(',').slice(8).join(',')
    const shown = clean(line)
    if (shown) cue.line = { start: cue.time, end: cue.time + (duration || 4), words: shown }
  }
  /** Whether a block of this track begins here. */
  isBlock(bytes, at) {
    const outer = element(bytes, at), id = outer && outer.id === ID.group ? ID.block : ID.simpleBlock
    if (!outer || (outer.id !== ID.group && outer.id !== id)) return false
    // Subtitles are never put together with others in one block, which two of the flags would say.
    for (const x of id === ID.block ? inside(bytes, outer.start, Math.min(bytes.length, outer.start + outer.size)) : [outer]) if (x.id === id) return sizeAt(bytes, x.start) === this.info.number && !(bytes[begin + 2] & 6)
    return false
  }

  get lines() { return this.cues.filter((x) => x.line).map((x) => x.line) }
  /** The picture that belongs to a moment, or null. That's also so while it's on its way. */
  pictureAt(time) {
    const last = this.covers(time, time) ? this.last(time) : -1, first = this.first(last)
    if (last < 0 || !this.cues[first].page || this.needsEarlier(time, first)) return null
    // It takes twenty times the room of its page, so only the one on screen is kept.
    const { shown } = this
    if (shown && shown.first === this.cues[first] && shown.last === this.cues[last]) return shown.picture
    const pgs = new PGS()
    let picture = null
    for (let i = first; i <= last; i++) picture = pgs.read(this.cues[i].page)
    this.shown = { first: this.cues[first], last: this.cues[last], picture }
    return picture
  }
  close() { this.isOpen = false; this.stops.forEach((x) => x.abort()); this.cues = []; this.shown = null }
}
