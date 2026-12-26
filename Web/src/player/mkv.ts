// Reads subtitles straight out of a Matroska file. Its index says where each one is, so only a few bytes around the
// moment being watched are fetched. A server would first have to read the whole file, which takes minutes for a big film.
import { unzlibSync } from 'fflate'
import { ID, data as copy, element, layout, number, packing, within, words, type Element, type Packing } from './ebml'
import type { Embedded, EmbeddedKind } from './renderer'

interface Track extends Packing { number: number; type: number; codec: string; setup: Uint8Array | null }
interface Block { time: number; duration: number; data: Uint8Array }
interface Cue { time: number; duration: number; cluster: number; relative: number; block?: Block; isDone: boolean; misses: number }

/** How much may be kept of pictures that were already shown. */
const MOST_BYTES = 48_000_000
const AT_ONCE = 4
/** The server couldn't be reached, which says nothing about what's in the file. */
class Away extends Error {}

export class EmbeddedSubtitles implements Embedded {
  kind: EmbeddedKind | null = null
  setup: Uint8Array | null = null
  onChange = () => {}
  private base = 0
  private tick = 0.001
  private info!: Track
  private cues: Cue[] = []
  private heads = new Map<number, Promise<number>>()
  private stop = new AbortController()
  private isBusy = false
  private waiting: number | null = null
  private held: Block[] | null = null
  private changes = 0
  private bytes = 0

  /** `place` is the number of the track among all the file's tracks. */
  constructor(private readonly url: string, private readonly place: number) {}

  private async fetch(from: number, length: number) {
    const answer = await fetch(this.url, { headers: { Range: `bytes=${from}-${from + length - 1}` }, signal: this.stop.signal }).catch(() => { throw new Away() })
    if (answer.status >= 500) { answer.body?.cancel(); throw new Away() }
    if (answer.status !== 206) { answer.body?.cancel(); throw new Error('This server only sends whole files') }
    return new Uint8Array(await answer.arrayBuffer().catch(() => { throw new Away() }))
  }
  /** Everything in one of the big parts at the start or the end of the file. */
  private async part(at: number, id: number) {
    let bytes = await this.fetch(at, 65536)
    const head = element(bytes, 0)
    if (!head || head.id !== id || head.size > 40_000_000) throw new Error("The file's index can't be read")
    if (head.head + head.size > bytes.length) bytes = await this.fetch(at, head.head + head.size)
    return { bytes, head }
  }

  /** Reads the index. Gives what the track is, or null when it isn't in there. */
  async open(): Promise<EmbeddedKind | null> {
    const found = layout(await this.fetch(0, 65536))
    if (!found) return null
    const { places } = found
    this.base = found.base
    const tracksAt = places.get(ID.tracks), cuesAt = places.get(ID.cues), infoAt = places.get(ID.info)
    if (tracksAt == null || cuesAt == null) return null
    const [info, tracks] = await Promise.all([infoAt == null ? null : this.part(infoAt, ID.info), this.part(tracksAt, ID.tracks)])
    if (info) for (const one of within(info.bytes, info.head)) if (one.id === ID.scale) this.tick = number(info.bytes, one) / 1e9
    const entries = [...within(tracks.bytes, tracks.head)].filter((one) => one.id === ID.track), entry = entries[this.place]
    if (!entry) return null
    this.info = readTrack(tracks.bytes, entry)
    const { type, isEncrypted, codec } = this.info, kind = /^S_HDMV\/PGS/.test(codec) ? 'pgs' : /^S_(TEXT\/)?(ASS|SSA)/.test(codec) ? 'ass' : /^S_TEXT\/UTF8/.test(codec) ? 'text' : codec === 'S_VOBSUB' ? 'dvd' : null
    if (type !== 17 || isEncrypted || !kind) return null
    const index = await this.part(cuesAt, ID.cues)
    this.cues = readIndex(index.bytes, index.head, this.info.number, this.tick)
    if (!this.cues.length || this.stop.signal.aborted) return null
    this.setup = this.info.setup
    return this.kind = kind
  }

  blocks() { return (this.held ??= this.cues.flatMap((one) => one.block ?? [])) }
  version() { return this.changes }
  private changed() { this.held = null; this.changes++; this.onChange() }

  /** Fetches what's shown from a bit before a moment until a minute and a half after it. */
  near(time: number) {
    if (this.isBusy || !this.kind || this.stop.signal.aborted) { this.waiting = time; return }
    // Pictures build on each other, so they start further back.
    const wanted = this.cues.filter((one) => !one.isDone && one.time >= time - (this.kind === 'pgs' ? 20 : 12) && one.time <= time + 90)
    if (!wanted.length) return
    this.isBusy = true
    // What's due comes first, and what's already over last.
    const isOver = (one: Cue) => one.time + (one.duration || 6) < time
    const batch = wanted.sort((a, b) => Number(isOver(a)) - Number(isOver(b)) || a.time - b.time).slice(0, AT_ONCE)
    Promise.all(batch.map((one) => this.read(one).then(() => { one.isDone = true }, (problem) => { if (!(problem instanceof Away) && ++one.misses > 2) one.isDone = true }))).then(() => {
      this.isBusy = false
      if (this.stop.signal.aborted) return
      if (this.bytes > MOST_BYTES) this.tidy(time)
      this.changed()
      const next = this.waiting ?? time
      this.waiting = null
      setTimeout(() => this.near(next), batch.some((one) => !one.isDone) ? 1000 : 0)
    })
  }
  /** Lets go of what's furthest away. It's fetched again if someone goes back there. */
  private tidy(time: number) {
    for (const one of this.cues.filter((cue) => cue.block).sort((a, b) => Math.abs(b.time - time) - Math.abs(a.time - time))) {
      if (this.bytes < MOST_BYTES / 2) break
      this.bytes -= one.block!.data.length
      one.block = undefined
      one.isDone = false
    }
  }

  private async read(cue: Cue) {
    const at = this.base + cue.cluster
    let head = this.heads.get(cue.cluster)
    if (!head) {
      head = this.fetch(at, 64).then((bytes) => { const found = element(bytes, 0); if (!found || found.id !== ID.cluster) throw new Error('Not a cluster'); return found.head })
      head.catch(() => this.heads.delete(cue.cluster))
      this.heads.set(cue.cluster, head)
    }
    const start = at + (await head) + cue.relative
    let bytes = await this.fetch(start, this.kind === 'pgs' ? 49152 : this.kind === 'dvd' ? 8192 : 2048)
    const outer = element(bytes, 0)
    if (!outer || (outer.id !== ID.group && outer.id !== ID.simpleBlock)) throw new Error('Not a block')
    if (outer.start + outer.size > bytes.length) bytes = await this.fetch(start, outer.start + outer.size)
    let block = outer, { duration } = cue
    if (outer.id === ID.group) for (const one of within(bytes, outer)) { if (one.id === ID.block) block = one; if (one.id === ID.duration) duration = number(bytes, one) * this.tick }
    // The number of the track, the time and the flags come first.
    let lead = 1
    while (lead < 8 && !(bytes[block.start] & (0x80 >> (lead - 1)))) lead++
    let data = bytes.slice(block.start + lead + 3, block.start + block.size)
    const { isZipped, prefix } = this.info
    if (isZipped) data = unzlibSync(data) as Uint8Array<ArrayBuffer>
    else if (prefix) { const whole = new Uint8Array(prefix.length + data.length); whole.set(prefix); whole.set(data, prefix.length); data = whole }
    if (!cue.block) this.bytes += data.length
    cue.block = { time: cue.time, duration, data }
  }

  close() { this.stop.abort(); this.onChange = () => {}; this.cues = []; this.held = null }
}

function readTrack(bytes: Uint8Array, entry: Element): Track {
  const track: Track = { number: 0, type: 0, codec: '', setup: null, ...packing(bytes, entry) }
  for (const one of within(bytes, entry)) {
    if (one.id === ID.number) track.number = number(bytes, one)
    if (one.id === ID.type) track.type = number(bytes, one)
    if (one.id === ID.codec) track.codec = words(bytes.subarray(one.start, one.start + one.size)).replace(/\0/g, '')
    if (one.id === ID.setup) track.setup = copy(bytes, one)
  }
  return track
}

/** Where each of a track's subtitles is. */
function readIndex(bytes: Uint8Array, head: Element, wanted: number, tick: number): Cue[] {
  const list: Cue[] = []
  for (const cue of within(bytes, head)) {
    if (cue.id !== ID.cue) continue
    let time = 0
    for (const one of within(bytes, cue)) {
      if (one.id === ID.cueTime) time = number(bytes, one) * tick
      if (one.id !== ID.cueTrack) continue
      const found: Cue = { time, duration: 0, cluster: -1, relative: -1, isDone: false, misses: 0 }
      let track = 0
      for (const part of within(bytes, one)) {
        if (part.id === ID.cueTrackNumber) track = number(bytes, part)
        if (part.id === ID.cueCluster) found.cluster = number(bytes, part)
        if (part.id === ID.cueRelative) found.relative = number(bytes, part)
        if (part.id === ID.cueDuration) found.duration = number(bytes, part) * tick
      }
      if (track === wanted && found.cluster >= 0 && found.relative >= 0) list.push(found)
    }
  }
  return list.sort((a, b) => a.time - b.time)
}

/** Whether a source is a file that this can read. */
export const isMatroska = (source: { Container?: string; Protocol?: string; IsInfiniteStream?: boolean }) => /mkv|matroska/i.test(source.Container ?? '') && source.Protocol !== 'Http' && !source.IsInfiniteStream
