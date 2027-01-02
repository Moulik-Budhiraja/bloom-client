// Reads the pictures and the sound out of a Matroska file while it arrives.
import { unzlibSync } from 'fflate'
import { ID, data, element, fraction, layout, number, packing, within, words, type Element, type Packing } from '../ebml'

export interface Colour { primaries: number; transfer: number; matrix: number; isFull: boolean; /** How bright the brightest spot and the brightest picture get. */ light?: [number, number]; mastering?: number[] }
export interface Track extends Packing {
  number: number
  type: number
  codec: string
  setup: Uint8Array | null
  /** How long one picture or one packet of sound lasts in seconds, or 0. */
  frame: number
  width: number; height: number
  /** How wide and how high it's meant to be shown. */
  shape: [number, number]
  /** How it has to be turned to be seen upright, in the numbers that an MP4 has for it. */
  turned?: Uint8Array
  colour: Colour | null
  rate: number; outputRate: number; channels: number
}
/** A picture that can be shown without the ones before it, and where its cluster is in the file. */
export interface Key { time: number; at: number }
/** Takes a file as it comes, in pieces of any size, and gives the blocks that are whole. */
export interface Tape { push(piece: Uint8Array): Block[]; /** When the next of a track is, where the file has a list that says so. */ coming?(track: number): number }
export interface Outline {
  keys: Key[]
  duration: number
  tracks: Track[]
  /** How to read these tracks from the last picture before a moment that can be shown by itself: when that is, and where in the file. */
  begin(time: number, tracks: Track[]): { time: number; at: number; tape: Tape }
}
export type Fetch = (from: number, length: number) => Promise<Uint8Array>

const START = 131_072, INDEX = 524_288
export const isMatroska = (bytes: Uint8Array) => bytes[0] === 0x1a && bytes[1] === 0x45 && bytes[2] === 0xdf && bytes[3] === 0xa3

/** Everything there is to know before reading: the tracks, and the index. Gives null for a file that can't be read here. */
export async function outline(bytes: Uint8Array, fetch: Fetch): Promise<Outline | null> {
  const found = layout(bytes)
  if (!found) return null
  const { base, places } = found, tracksAt = places.get(ID.tracks), cuesAt = places.get(ID.cues), infoAt = places.get(ID.info)
  if (tracksAt == null || cuesAt == null || infoAt == null) return null
  const part = async (at: number, id: number, guess: number) => {
    let some = at < bytes.length ? bytes.subarray(at) : await fetch(at, guess), head = element(some, 0)
    if (!head || head.id !== id || head.size > 40_000_000) return null
    if (head.start + head.size > some.length) { some = await fetch(at, head.start + head.size); head = element(some, 0)! }
    return { some, head }
  }
  const [info, tracks, cues] = await Promise.all([part(infoAt, ID.info, START), part(tracksAt, ID.tracks, START), part(cuesAt, ID.cues, INDEX)])
  if (!info || !tracks || !cues) return null
  let tick = 0.001, length = 0
  for (const one of within(info.some, info.head)) { if (one.id === ID.scale) tick = number(info.some, one) / 1e9; if (one.id === ID.length) length = fraction(info.some, one) }
  const all = [...within(tracks.some, tracks.head)].filter((one) => one.id === ID.track).map((one) => readTrack(tracks.some, one)), video = all.find((one) => one.type === 1)
  const keys = video ? readKeys(cues.some, cues.head, video.number, tick, base) : []
  if (!keys.length) return null
  const first = Math.min(places.get(ID.cluster) ?? Infinity, keys[0].at)
  return {
    duration: length * tick, tracks: all, keys,
    begin(time, wanted) {
      const key = keyAt(keys, time)
      // The index may lead to a cluster that begins before its picture.
      return { time: startOf(key, time), at: key.time <= time ? key.at : first, tape: new Blocks(new Map(wanted.map((one) => [one.number, one])), tick) }
    },
  }
}

export function readTrack(bytes: Uint8Array, entry: Element): Track {
  const track: Track = { number: 0, type: 0, codec: '', setup: null, frame: 0, width: 0, height: 0, shape: [0, 0], colour: null, rate: 0, outputRate: 0, channels: 1, ...packing(bytes, entry) }
  for (const one of within(bytes, entry)) switch (one.id) {
    case ID.number: track.number = number(bytes, one); break
    case ID.type: track.type = number(bytes, one); break
    case ID.codec: track.codec = words(bytes.subarray(one.start, one.start + one.size)).replace(/\0/g, ''); break
    case ID.setup: track.setup = data(bytes, one); break
    case ID.frameLength: track.frame = number(bytes, one) / 1e9; break
    case ID.audio: for (const part of within(bytes, one)) { if (part.id === ID.rate) track.rate = fraction(bytes, part); if (part.id === ID.outputRate) track.outputRate = fraction(bytes, part); if (part.id === ID.channels) track.channels = number(bytes, part) } break
    case ID.video: readPicture(bytes, one, track); break
  }
  return track
}
function readPicture(bytes: Uint8Array, entry: Element, track: Track) {
  const has = new Map<number, number>()
  for (const one of within(bytes, entry)) if (one.id === ID.colour) track.colour = readColour(bytes, one); else if (one.size <= 8) has.set(one.id, number(bytes, one))
  const get = (id: number) => has.get(id) ?? 0
  track.width = get(ID.width)
  track.height = get(ID.height)
  const seen: [number, number] = [track.width - get(ID.cropLeft) - get(ID.cropRight), track.height - get(ID.cropTop) - get(ID.cropBottom)]
  // Shown sizes are only ever a shape here, whatever they're counted in. 4 stands for not knowing.
  const [across, down] = get(ID.shownUnit) < 4 && get(ID.shownWidth) && get(ID.shownHeight) ? [get(ID.shownWidth), get(ID.shownHeight)] : seen
  // That's the shape of what's left after cutting the edges off, which no browser does. The whole picture is as much larger as it has more dots.
  track.shape = [across * track.width / seen[0], down * track.height / seen[1]]
}
function readColour(bytes: Uint8Array, entry: Element): Colour {
  const has = new Map<number, number>()
  let mastering: number[] | undefined
  for (const one of within(bytes, entry)) if (one.id === ID.mastering) { const all = [...within(bytes, one)].sort((a, b) => a.id - b.id).map((part) => fraction(bytes, part)); if (all.length === 10) mastering = all } else has.set(one.id, number(bytes, one))
  const light: [number, number] | undefined = has.has(ID.brightest) ? [has.get(ID.brightest)!, has.get(ID.average) ?? 0] : undefined
  return { primaries: has.get(ID.primaries) ?? 2, transfer: has.get(ID.transfer) ?? 2, matrix: has.get(ID.matrix) ?? 2, isFull: has.get(ID.range) === 2, light, mastering }
}

function readKeys(bytes: Uint8Array, head: Element, wanted: number, tick: number, base: number): Key[] {
  const list: Key[] = []
  for (const cue of within(bytes, head)) {
    if (cue.id !== ID.cue) continue
    let time = 0
    for (const one of within(bytes, cue)) {
      if (one.id === ID.cueTime) time = number(bytes, one) * tick
      if (one.id !== ID.cueTrack) continue
      let track = 0, at = -1
      for (const part of within(bytes, one)) { if (part.id === ID.cueTrackNumber) track = number(bytes, part); if (part.id === ID.cueCluster) at = number(bytes, part) }
      if (track === wanted && at >= 0) list.push({ time, at: base + at })
    }
  }
  return list.sort((a, b) => a.time - b.time)
}

/** A film can have sound for a while before its first picture. */
export const LATE = 0.3
/** Where to begin for a moment: at the picture that it needs, or at the moment itself when there's no picture until later. */
export const startOf = (key: Key, time: number) => (key.time > time + LATE ? Math.max(0, time) : key.time)
/** The last picture up to a moment that can be shown by itself. */
export function keyAt(keys: Key[], time: number): Key {
  let low = 0, high = keys.length - 1
  while (low < high) { const middle = Math.ceil((low + high) / 2); if (keys[middle].time <= time) low = middle; else high = middle - 1 }
  return keys[low]
}

export interface Block { track: number; time: number; /** 0 when the file doesn't say. */ duration: number; isKey: boolean; frames: Uint8Array[] }

/** What has arrived of a file and wasn't used yet. */
export class Held {
  private bytes = new Uint8Array(1 << 20)
  private from = 0
  private to = 0
  get rest() { return this.bytes.subarray(this.from, this.to) }
  drop(count: number) { this.from += count; if (this.from >= this.to) this.from = this.to = 0 }
  /** Has room for this many from here on. */
  fit(size: number) {
    if (this.from + size <= this.bytes.length) return
    const { rest } = this
    if (size > this.bytes.length) { const more = new Uint8Array(size * 1.5); more.set(rest); this.bytes = more } else this.bytes.copyWithin(0, this.from, this.to)
    this.to = rest.length
    this.from = 0
  }
  add(piece: Uint8Array) { this.fit(this.to - this.from + piece.length); this.bytes.set(piece, this.to); this.to += piece.length }
}

/** It has to begin at a cluster. */
export class Blocks implements Tape {
  private held = new Held()
  private passes = 0
  private clock = 0

  constructor(private readonly tracks: Map<number, Packing>, private readonly tick: number) {}

  push(piece: Uint8Array): Block[] {
    if (this.passes > 0) { const some = Math.min(this.passes, piece.length); this.passes -= some; piece = piece.subarray(some) }
    if (piece.length) this.held.add(piece)
    const found: Block[] = []
    for (;;) {
      const bytes = this.held.rest, one = element(bytes, 0)
      if (!one) { if (bytes.length > 12) throw new Error('The file is damaged'); return found }
      // What's in a cluster comes after its name like everything else.
      if (one.id === ID.cluster) { this.held.drop(one.head); continue }
      const end = one.start + one.size, isWanted = one.id === ID.time || one.id === ID.simpleBlock || one.id === ID.group
      if (isWanted && end > 200_000_000) throw new Error('The file is damaged')
      if (!isWanted) {
        if (end === Infinity) throw new Error('The file is damaged')
        if (end > bytes.length) { this.passes = end - bytes.length; this.held.drop(bytes.length); return found }
      } else if (end > bytes.length) { this.held.fit(end); return found } else if (one.id === ID.time) this.clock = number(bytes, one)
      else { const block = this.read(bytes, one); if (block) found.push(block) }
      this.held.drop(end)
    }
  }

  private read(bytes: Uint8Array, outer: Element): Block | null {
    let block = outer, duration = 0, refers = false
    if (outer.id === ID.group) for (const one of within(bytes, outer)) { if (one.id === ID.block) block = one; if (one.id === ID.duration) duration = number(bytes, one) * this.tick; if (one.id === ID.reference) refers = true }
    if (outer.id === ID.group && block === outer) return null
    let lead = 1
    while (lead < 8 && !(bytes[block.start] & (0x80 >> (lead - 1)))) lead++
    let track = bytes[block.start] & (0xff >> lead)
    for (let i = 1; i < lead; i++) track = track * 256 + bytes[block.start + i]
    const how = this.tracks.get(track)
    if (!how) return null
    const at = block.start + lead, offset = (bytes[at] << 8 | bytes[at + 1]) << 16 >> 16, flags = bytes[at + 2]
    const frames = split(bytes.subarray(at + 3, block.start + block.size), flags >> 1 & 3).map((one) => unpack(one, how))
    return { track, time: (this.clock + offset) * this.tick, duration, isKey: outer.id === ID.simpleBlock ? !!(flags & 0x80) : !refers, frames }
  }
}

/** Every frame gets bytes of its own, because what they were read from is used again. */
function unpack(bytes: Uint8Array, { isZipped, prefix }: Packing) {
  if (isZipped) return unzlibSync(bytes)
  if (!prefix) return bytes.slice()
  const whole = new Uint8Array(prefix.length + bytes.length)
  whole.set(prefix)
  whole.set(bytes, prefix.length)
  return whole
}

/** One block can hold several small frames. There are three ways to say how long each of them is. */
export function split(bytes: Uint8Array, lacing: number): Uint8Array[] {
  if (!lacing) return [bytes]
  const count = bytes[0] + 1, sizes: number[] = []
  let at = 1
  if (lacing === 2) for (let i = 1; i < count; i++) sizes.push((bytes.length - 1) / count)
  if (lacing === 1) for (let i = 1; i < count; i++) { let size = 0, byte; do { byte = bytes[at++]; size += byte } while (byte === 255); sizes.push(size) }
  if (lacing === 3) for (let i = 1; i < count; i++) {
    let length = 1
    while (length < 8 && !(bytes[at] & (0x80 >> (length - 1)))) length++
    let value = bytes[at] & (0xff >> length)
    for (let j = 1; j < length; j++) value = value * 256 + bytes[at + j]
    at += length
    // Every size after the first is how much longer or shorter it is than the one before.
    sizes.push(i === 1 ? value : sizes[i - 2] + value - (2 ** (7 * length - 1) - 1))
  }
  const frames = sizes.map((size) => { const one = bytes.subarray(at, at + size); at += size; return one })
  return [...frames, bytes.subarray(at)]
}
