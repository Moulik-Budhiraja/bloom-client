// Reads the pictures and the sound out of an MP4 file while it arrives. The list of everything that's in it is in one place, often at the very end.
import { VIDEO_SCALE } from './boxes'
import { Held, keyAt, startOf, type Block, type Colour, type Fetch, type Outline, type Tape, type Track } from './matroska'

const START = 65536, STRAIGHT = '1,0,0,0,1,0,0,0,16384'
interface Box { name: string; start: number; end: number }
const view = (bytes: Uint8Array) => new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
const nameAt = (bytes: Uint8Array, at: number) => String.fromCharCode(...bytes.subarray(at, at + 4))
export const isMp4 = (bytes: Uint8Array) => nameAt(bytes, 4) === 'ftyp'

/** What's at a place: its name, where its contents begin, and how long it is with its head. */
function boxAt(bytes: Uint8Array, at: number): { name: string; head: number; size: number } | null {
  if (at + 16 > bytes.length) return null
  const data = view(bytes), short = data.getUint32(at), size = short === 1 ? Number(data.getBigUint64(at + 8)) : short
  return { name: nameAt(bytes, at + 4), head: short === 1 ? 16 : 8, size: size || Infinity }
}
function* boxes(bytes: Uint8Array, from: number, to: number): Generator<Box> {
  const data = view(bytes)
  for (let at = from; at + 8 <= to;) {
    let size = data.getUint32(at), head = 8
    if (size === 1 && at + 16 <= to) { size = Number(data.getBigUint64(at + 8)); head = 16 }
    if (size === 0) size = to - at
    if (size < head || at + size > to) return
    yield { name: nameAt(bytes, at + 4), start: at + head, end: at + size }
    at += size
  }
}
const inside = (bytes: Uint8Array, box: Box | undefined, skip = 0) => (box ? [...boxes(bytes, box.start + skip, box.end)] : [])
function find(bytes: Uint8Array, box: Box | undefined, ...path: string[]): Box | undefined {
  for (const name of path) box = inside(bytes, box).find((one) => one.name === name)
  return box
}

/** Where every sample of a track is, and when it's shown. */
interface Table { offsets: Float64Array; sizes: (at: number) => number; times: Float64Array; /** Those that can be shown without the ones before them, or nothing when all can. */ keys: number[] | null }
interface Listed extends Track { box: Box; /** Its own ticks in a second, and how many of them go before the film begins. */ scale: number; lead: number }

export async function outline(start: Uint8Array, fetch: Fetch): Promise<Outline | null> {
  // Films don't come with more than a few boxes, and this one is before or after everything else.
  let bytes = start, base = 0, at = 0, list: Uint8Array | null = null
  for (let tries = 0; !list && tries < 24; tries++) {
    if (at - base + 16 > bytes.length) { bytes = await fetch(at, START); base = at }
    const one = boxAt(bytes, at - base)
    if (!one || one.size < one.head) return null
    if (one.name === 'moov') { if (one.size > 80_000_000) return null; list = at - base + one.size <= bytes.length ? bytes.subarray(at - base, at - base + one.size) : await fetch(at, one.size) }
    at += one.size
    if (!Number.isFinite(at)) return null
  }
  if (!list) return null
  const moov: Box = { name: 'moov', start: boxAt(list, 0)!.head, end: list.length }, all = inside(list, moov), head = all.find((one) => one.name === 'mvhd'), data = view(list)
  if (!head) return null
  const [tick, length] = clock(data, head), tracks = all.filter((one) => one.name === 'trak').map((one, i) => readTrack(list, one, i + 1, tick)), video = tracks.find((one) => one.type === 1), tables = new Map<number, Table>()
  const tableOf = (track: Listed) => { let table = tables.get(track.number); if (!table) tables.set(track.number, table = readTable(list, track)); return table }
  if (!video) return null
  const table = tableOf(video), count = table.offsets.length, keys = (table.keys ?? Array.from({ length: count }, (_, at) => at)).map((at) => ({ time: Math.max(0, table.times[at]), at }))
  hurry(table.times)
  if (!keys.length) return null
  return {
    duration: length / tick, tracks, keys,
    begin(time, wanted) {
      const key = keyAt(keys, time), start = startOf(key, time), lanes: Lane[] = []
      for (const one of wanted) {
        const track = one as Listed, table = tableOf(track), isVideo = track === video
        lanes.push({ track: track.number, table, next: isVideo ? key.at : firstFrom(table.times, Math.max(start - 0.05, -0.012)), isKey: isVideo && table.keys ? new Set(table.keys) : null })
      }
      const from = Math.min(...lanes.map(({ table, next }) => table.offsets[next] ?? Infinity)), far = Math.max(...lanes.map(({ table, next }) => table.offsets[next] ?? 0))
      // Pictures and sound are next to each other in every film that's meant to be streamed.
      if (far - from > 40_000_000) throw new Error('The sound is too far away from the picture')
      return { time: start, at: from, tape: new Samples(lanes, from) }
    },
  }
}

/** A film can begin between two pictures that stand by themselves. Those before that aren't to be seen, but the ones after can't be decoded without them, so they all pass in the first moment. */
function hurry(times: Float64Array) {
  const early = times.reduce((count, time) => count + (time < 0 ? 1 : 0), 0) / VIDEO_SCALE, all: number[] = []
  if (early) times.forEach((time, at) => { if (time < early) all.push(at) })
  all.sort((a, b) => times[a] - times[b]).forEach((at, i) => { times[at] = i / VIDEO_SCALE })
}
/** The first of these that isn't before a moment. */
function firstFrom(times: Float64Array, wanted: number): number {
  let low = 0, high = times.length
  while (low < high) { const middle = low + high >> 1; if (times[middle] < wanted) low = middle + 1; else high = middle }
  return low
}
/** How many ticks there are in a second, and how many in all. */
function clock(data: DataView, { start }: Box): [number, number] {
  return data.getUint8(start) === 1 ? [data.getUint32(start + 20), Number(data.getBigUint64(start + 24))] : [data.getUint32(start + 12), data.getUint32(start + 16)]
}

function readTrack(bytes: Uint8Array, box: Box, number: number, tick: number): Listed {
  const data = view(bytes), track: Listed = { number, type: 0, codec: '', setup: null, frame: 0, width: 0, height: 0, shape: [0, 0], colour: null, rate: 0, outputRate: 0, channels: 1, isZipped: false, isEncrypted: false, prefix: null, box, scale: 1, lead: 0 }
  const media = find(bytes, box, 'mdia'), time = find(bytes, media, 'mdhd'), handler = find(bytes, media, 'hdlr'), list = find(bytes, media, 'minf', 'stbl', 'stsd'), entry = inside(bytes, list, 8)[0]
  if (!time || !handler || !entry) return track
  track.scale = clock(data, time)[0]
  const kind = nameAt(bytes, handler.start + 8)
  track.type = kind === 'vide' ? 1 : kind === 'soun' ? 2 : 0
  track.isEncrypted = /^enc/.test(entry.name)
  // A film can begin somewhere inside a track, or a moment before it.
  const edits = find(bytes, box, 'edts', 'elst')
  if (edits) {
    const isLong = data.getUint8(edits.start) === 1, size = isLong ? 20 : 12
    for (let at = edits.start + 8, left = data.getUint32(edits.start + 4); left > 0 && at + size <= edits.end; at += size, left--) {
      const lasts = isLong ? Number(data.getBigUint64(at)) : data.getUint32(at), from = isLong ? Number(data.getBigInt64(at + 8)) : data.getInt32(at + 4)
      if (from >= 0) { track.lead -= from; break }
      track.lead += lasts / tick * track.scale
    }
  }
  if (track.type === 1) readPicture(bytes, entry, track)
  const about = find(bytes, box, 'tkhd'), at = about ? about.start + (data.getUint8(about.start) === 1 ? 52 : 40) : 0
  if (about && at + 36 <= about.end && Array.from({ length: 9 }, (_, i) => data.getInt32(at + i * 4) / 65536).join() !== STRAIGHT) track.turned = bytes.slice(at, at + 36)
  if (track.type === 2) readSound(bytes, entry, track)
  return track
}

const PICTURES: Record<string, [string, string]> = { avc1: ['V_MPEG4/ISO/AVC', 'avcC'], avc3: ['V_MPEG4/ISO/AVC', 'avcC'], hvc1: ['V_MPEGH/ISO/HEVC', 'hvcC'], hev1: ['V_MPEGH/ISO/HEVC', 'hvcC'], dvh1: ['V_MPEGH/ISO/HEVC', 'hvcC'], dvhe: ['V_MPEGH/ISO/HEVC', 'hvcC'], av01: ['V_AV1', 'av1C'] }
function readPicture(bytes: Uint8Array, entry: Box, track: Track) {
  const data = view(bytes), [codec, setup] = PICTURES[entry.name] ?? ['', ''], parts = inside(bytes, entry, 78), part = (name: string) => parts.find((one) => one.name === name), light = part('clli'), mastering = part('mdcv'), dots = part('pasp')
  track.codec = codec
  track.width = data.getUint16(entry.start + 24)
  track.height = data.getUint16(entry.start + 26)
  const own = part(setup), colour = parts.find((one) => one.name === 'colr' && nameAt(bytes, one.start) === 'nclx')
  track.setup = own ? bytes.slice(own.start, own.end) : null
  track.shape = dots ? [track.width * data.getUint32(dots.start), track.height * data.getUint32(dots.start + 4)] : [track.width, track.height]
  if (!colour) return
  const made: Colour = track.colour = { primaries: data.getUint16(colour.start + 4), transfer: data.getUint16(colour.start + 6), matrix: data.getUint16(colour.start + 8), isFull: data.getUint8(colour.start + 10) > 127 }
  if (light) made.light = [data.getUint16(light.start), data.getUint16(light.start + 2)]
  if (mastering) { const spot = (i: number) => data.getUint16(mastering.start + i * 2) / 50000, bright = (i: number) => data.getUint32(mastering.start + 16 + i * 4) / 10000; made.mastering = [spot(4), spot(5), spot(0), spot(1), spot(2), spot(3), spot(6), spot(7), bright(0), bright(1)] }
}

const SOUNDS: Record<string, string> = { 'ac-3': 'A_AC3', 'ec-3': 'A_EAC3' }
function readSound(bytes: Uint8Array, entry: Box, track: Track) {
  const data = view(bytes), version = data.getUint16(entry.start + 8), more = version === 1 ? 16 : version === 2 ? 36 : 0
  track.codec = SOUNDS[entry.name] ?? ''
  track.channels = data.getUint16(entry.start + 16)
  track.rate = track.outputRate = data.getUint16(entry.start + 24)
  const parts = inside(bytes, entry, 28 + more), wave = parts.find((one) => one.name === 'wave'), about = (wave ? inside(bytes, wave) : parts).find((one) => one.name === 'esds')
  if (entry.name !== 'mp4a' || !about) return
  // What's inside is in boxes of another kind, which say how long they are seven bits at a time.
  let at = about.start + 4, object = 0
  while (at < about.end) {
    const tag = bytes[at++]
    let size = 0, byte
    do { byte = bytes[at++]; size = size << 7 | byte & 127 } while (byte > 127 && at < about.end)
    if (tag === 3) { const flags = bytes[at + 2]; at += 3 + (flags & 128 ? 2 : 0) + (flags & 64 ? 1 + bytes[at + 3] : 0) + (flags & 32 ? 2 : 0) } else if (tag === 4) { object = bytes[at]; at += 13 } else {
      if (tag === 5) track.setup = bytes.slice(at, at + size)
      at += size
    }
  }
  if (![0x40, 0x66, 0x67, 0x68].includes(object) || !track.setup || track.setup.length < 2) return
  track.codec = 'A_AAC'
  const layout = track.setup[1] >> 3 & 15
  if ((track.setup[0] & 7) << 1 !== 14 && layout > 0 && layout < 8) track.channels = layout === 7 ? 8 : layout
}

function readTable(bytes: Uint8Array, { box, scale, lead }: Listed): Table {
  const data = view(bytes), parts = inside(bytes, find(bytes, box, 'mdia', 'minf', 'stbl')), part = (name: string) => parts.find((one) => one.name === name)
  const lengths = part('stsz'), short = part('stco'), long = part('co64'), chunks = part('stsc'), steps = part('stts'), shifts = part('ctts'), sure = part('stss')
  if (!lengths || !(short ?? long) || !chunks || !steps) return { offsets: new Float64Array(0), sizes: () => 0, times: new Float64Array(0), keys: null }
  const same = data.getUint32(lengths.start + 4), count = data.getUint32(lengths.start + 8), sizes = same ? () => same : (at: number) => data.getUint32(lengths.start + 12 + at * 4)
  const offsets = new Float64Array(count), times = new Float64Array(count), places = (short ?? long)!, placeCount = data.getUint32(places.start + 4), runs = data.getUint32(chunks.start + 4)
  for (let run = 0, at = 0; run < runs && at < count; run++) {
    const here = chunks.start + 8 + run * 12, first = data.getUint32(here), each = data.getUint32(here + 4), last = run + 1 < runs ? data.getUint32(here + 12) - 1 : placeCount
    for (let chunk = first; chunk <= last && at < count; chunk++) {
      let place = long ? Number(data.getBigUint64(places.start + 8 + (chunk - 1) * 8)) : data.getUint32(places.start + 8 + (chunk - 1) * 4)
      for (let i = 0; i < each && at < count; i++) { offsets[at] = place; place += sizes(at++) }
    }
  }
  for (let run = 0, at = 0, now = lead, all = data.getUint32(steps.start + 4); run < all; run++) { const many = data.getUint32(steps.start + 8 + run * 8), step = data.getUint32(steps.start + 12 + run * 8); for (let i = 0; i < many && at < count; i++) { times[at++] = now; now += step } }
  if (shifts) for (let run = 0, at = 0, all = data.getUint32(shifts.start + 4); run < all; run++) { const many = data.getUint32(shifts.start + 8 + run * 8), shift = data.getInt32(shifts.start + 12 + run * 8); for (let i = 0; i < many && at < count; i++) times[at++] += shift }
  for (let at = 0; at < count; at++) times[at] /= scale
  return { offsets, sizes, times, keys: sure ? Array.from({ length: data.getUint32(sure.start + 4) }, (_, i) => data.getUint32(sure.start + 8 + i * 4) - 1) : null }
}

interface Lane { track: number; table: Table; next: number; isKey: Set<number> | null }
/** Takes a file as it comes, from where the first of its samples is, and gives those that are whole in the order they're in there. */
class Samples implements Tape {
  private held = new Held()
  constructor(private readonly lanes: Lane[], /** Which part of the file the first held byte is. */ private at: number) {}
  push(piece: Uint8Array): Block[] {
    const found: Block[] = []
    this.held.add(piece)
    for (;;) {
      let lane: Lane | undefined
      for (const one of this.lanes) if (one.next < one.table.offsets.length && (!lane || one.table.offsets[one.next] < lane.table.offsets[lane.next])) lane = one
      const bytes = this.held.rest
      if (!lane) { this.drop(bytes.length); return found }
      const { table, next, track, isKey } = lane, skip = table.offsets[next] - this.at, size = table.sizes(next)
      if (skip < 0) throw new Error('The file is out of order')
      if (skip >= bytes.length) { this.drop(bytes.length); return found }
      if (skip + size > bytes.length) { this.drop(skip); this.held.fit(size); return found }
      found.push({ track, time: table.times[next], duration: 0, isKey: !isKey || isKey.has(next), frames: [bytes.slice(skip, skip + size)] })
      this.drop(skip + size)
      lane.next++
    }
  }
  coming(track: number) { const { table, next } = this.lanes.find((one) => one.track === track)!; return table.times[next] ?? Infinity }
  private drop(count: number) { this.held.drop(count); this.at += count }
}
