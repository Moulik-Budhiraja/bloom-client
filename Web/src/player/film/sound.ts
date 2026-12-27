// Gets a film's sound into a shape the browser takes: as it is where the browser knows it, and decoded and packed anew where it doesn't.
import { isFirefox, isWebKit } from '../../state/device'
import { aacKind, dolbyKind, flacKind, opusKind, type Kind, type Sample } from './boxes'
import { about, MOST, pack } from './flac'
import type { Track } from './matroska'

/** What a program that decodes one kind of sound gives back. */
export interface Decoded { pcmData: ArrayBuffer; format: string; channels: number; sampleRate: number; sampleCount: number; /** The time of the packet it came from. */ pts: number | null }
export interface Packet { data: Uint8Array; /** Unknown for those that came in one block with others, unless the file says how long each is. */ time: number | null }
export interface Decoder { init(codec: string): Promise<void>; decode(packets: Packet[]): Promise<Decoded[]>; /** Forgets what came before. */ reset(): void; close(): void }
export type DecoderName = 'ac3' | 'dts' | 'truehd'
export const PACKED = 'audio/mp4; codecs="fLaC"'

const DECODERS: [RegExp, DecoderName, string][] = [[/^A_AC3/, 'ac3', 'ac3'], [/^A_EAC3/, 'ac3', 'eac3'], [/^A_DTS/, 'dts', 'dts'], [/^A_TRUEHD/, 'truehd', 'truehd']]

export interface Sound {
  /** What to call it when the browser is asked to take it. */
  type: string
  /** Takes the packets of one block. `done` gets what's ready in order, with all about its kind. That's only known after the first packets for some, and it can change. */
  push(frames: Uint8Array[], time: number): void
  /** There's nothing to be heard up to a moment. A player stands still where a film has no sound at all, so it gets silence. */
  rest(to: number): void
  /** Gives everything that's still held back. */
  finish(): Promise<void>
  /** Goes on somewhere else in the film. */
  reset(from: number): void
  close(): void
}
type Done = (samples: Sample[], kind: Kind) => void

/** Keeps the time by counting samples. The file only says it to a thousandth of a second, which would leave a tiny gap or overlap after every packet. */
class Clock {
  private next: number | null = null
  constructor(private readonly rate: number, /** Where the sound has to begin. */ private readonly from: number) {}
  /** Up to where there's sound. */
  get end() { return this.next == null ? this.from : this.next / this.rate }
  /** When the next packet is heard, and how much is missing before it. */
  at(time: number | null): { at: number; gap: number } {
    const said = time == null ? this.next ?? Math.round(this.from * this.rate) : Math.round(time * this.rate), wanted = this.next ?? Math.min(said, Math.round(this.from * this.rate)), off = said - wanted
    if (this.next == null || Math.abs(off) > this.rate * 0.06) this.next = Math.max(0, said)
    return { at: this.next, gap: off > this.rate * 0.06 ? off : 0 }
  }
  pass(count: number) { this.next! += count }
}

/** How a stretch without any sound is written. */
interface Quiet { kind: Kind; frame: Uint8Array; /** How many samples are in it. */ length: number }
function silence({ kind, frame, length }: Quiet, from: number, to: number): Sample[] {
  const samples: Sample[] = []
  for (let at = Math.round(from * kind.scale); at + length <= to * kind.scale; at += length) samples.push({ data: frame, at, duration: length, shift: 0, isKey: true })
  return samples
}
/** One frame of nothing, for as many channels as there are. */
const NOTHING: Record<number, number[]> = {
  1: [0, 200, 0, 128, 35, 128], 2: [33, 0, 73, 144, 2, 25, 0, 35, 128], 3: [0, 200, 0, 128, 32, 132, 1, 38, 64, 8, 100, 0, 142], 4: [0, 200, 0, 128, 32, 132, 1, 38, 64, 8, 100, 0, 128, 44, 128, 8, 2, 56],
  5: [0, 200, 0, 128, 32, 132, 1, 38, 64, 8, 100, 0, 130, 48, 4, 153, 0, 33, 144, 2, 56], 6: [0, 200, 0, 128, 32, 132, 1, 38, 64, 8, 100, 0, 130, 48, 4, 153, 0, 33, 144, 2, 0, 178, 0, 32, 8, 224],
}

/** Every browser takes this between two parts of another kind. */
const QUIET: Quiet = { kind: aacKind(Uint8Array.of(0x11, 0x90), 48000, 2, false), frame: Uint8Array.from(NOTHING[2]), length: 1024 }

class Passing implements Sound {
  private kind: Kind | null = null
  private clock: Clock | null = null
  private from = 0
  constructor(readonly type: string, private readonly describe: (first: Uint8Array) => Kind | null, private readonly count: (frame: Uint8Array) => number, private readonly done: Done, private readonly quiet = QUIET) {}
  push(frames: Uint8Array[], time: number) {
    const kind = this.kind ??= this.describe(frames[0]), samples: Sample[] = []
    if (!kind) throw new Error("The sound can't be read")
    if (time - this.end > 0.06) this.rest(time)
    const clock = this.clock ??= new Clock(kind.scale, this.end)
    // Only the first of several in one block has the time that the block says.
    frames.forEach((data, i) => {
      if (!data.length) return
      const duration = this.count(data), { at } = clock.at(i ? null : time)
      samples.push({ data, at, duration, shift: 0, isKey: true })
      clock.pass(duration)
    })
    this.done(samples, kind)
  }
  private get end() { return this.clock?.end ?? this.from }
  rest(to: number) {
    const samples = silence(this.quiet, this.end, to)
    if (!samples.length) return
    this.done(samples, this.quiet.kind)
    this.reset(this.end + samples.length * this.quiet.length / this.quiet.kind.scale)
  }
  async finish() {}
  reset(from: number) { this.clock = null; this.from = from }
  close() {}
}

/** The first bits of a frame, one number after another. */
function reader(bytes: Uint8Array) { let at = 0; return (bits: number) => { let n = 0; while (bits--) { n = n * 2 + (bytes[at >> 3] >> 7 - (at & 7) & 1); at++ } return n } }
const SPEAKERS = [2, 1, 2, 3, 3, 4, 4, 5], DOLBY_RATES = [48000, 44100, 32000], BLOCKS = [1, 2, 3, 6]

/** Dolby's sound says in every frame what it is. */
export function dolby(frame: Uint8Array): Kind | null {
  if (frame[0] !== 0x0b || frame[1] !== 0x77) return null
  const isOld = frame[5] >> 3 <= 10
  if (isOld) {
    const read = reader(frame.subarray(4)), rate = read(2), size = read(6), version = read(5), mode = read(3), layout = read(3)
    if (layout & 1 && layout !== 1) read(2)
    if (layout & 4) read(2)
    if (layout === 2) read(2)
    const bass = read(1)
    if (rate > 2) return null
    const bits = rate * 2 ** 22 + version * 2 ** 17 + mode * 2 ** 14 + layout * 2 ** 11 + bass * 2 ** 10 + (size >> 1) * 2 ** 5
    return dolbyKind('ac-3', [bits >>> 16 & 255, bits >>> 8 & 255, bits & 255], DOLBY_RATES[rate], SPEAKERS[layout] + bass)
  }
  const { size, blocks, rate, layout, bass, version, mode, extension } = newer(frame), more = frame.subarray(size)
  // Some have two channels more in a frame that goes with the first one.
  const second = more[0] === 0x0b && more[1] === 0x77 && more[2] >> 6 === 1 ? newer(more) : null, average = Math.round(size * 8 * rate / (256 * blocks) / 1000)
  const bits = [[average, 13], [0, 3], [DOLBY_RATES.indexOf(rate), 2], [version, 5], [0, 2], [mode, 3], [layout, 3], [bass, 1], [0, 3], [second ? 1 : 0, 4], [second ? second.places : 0, second ? 9 : 1]], bytes: number[] = []
  let kept = 0, count = 0
  for (const [value, length] of bits) for (let i = length - 1; i >= 0; i--) { kept = kept * 2 + (value >> i & 1); if (++count === 8) { bytes.push(kept); kept = count = 0 } }
  // Atmos is a layer on top, and a player has to be told to look for it.
  return dolbyKind('ec-3', [...bytes, ...(extension ? [1, extension] : [])], rate, SPEAKERS[layout] + bass + (second ? 2 : 0))
}
function newer(frame: Uint8Array) {
  const read = reader(frame.subarray(2)), kind = read(2)
  read(3)
  const size = (read(11) + 1) * 2, code = read(2), half = read(2), blocks = code === 3 ? 6 : BLOCKS[half], rate = code === 3 ? DOLBY_RATES[half] / 2 : DOLBY_RATES[code], layout = read(3), bass = read(1), version = read(5)
  return { kind, size, blocks, rate, layout, bass, version, ...details(read, kind, layout, blocks, code, bass) }
}
/** Reads on as far as what says that there's more to the sound than channels. */
function details(read: (bits: number) => number, kind: number, layout: number, blocks: number, code: number, bass: number) {
  let places = 0, mode = 0, extension = 0
  for (let i = layout ? 1 : 2; i > 0; i--) { read(5); if (read(1)) read(8) }
  if (kind === 1 && read(1)) { const map = read(16); places = map >> 5 & 31 | (map & 16) << 4 }
  if (read(1)) {
    if (layout > 2) read(2)
    if (layout & 1 && layout > 2) read(6)
    if (layout & 4) read(6)
    if (bass && read(1)) read(5)
    if (!kind) {
      for (let i = layout ? 1 : 2; i > 0; i--) if (read(1)) read(6)
      if (read(1)) read(6)
      const mix = read(2)
      if (mix === 1) read(5); else if (mix === 2) read(12); else if (mix === 3) { const length = (read(5) + 2) * 8; for (let i = 0; i < length; i++) read(1) }
      if (layout < 2) for (let i = layout ? 1 : 2; i > 0; i--) if (read(1)) read(14)
      if (read(1)) { if (blocks === 1) read(5); else for (let i = 0; i < blocks; i++) if (read(1)) read(5) }
    }
  }
  if (read(1)) {
    mode = read(3); read(2)
    if (layout === 2) read(4)
    if (layout >= 6) read(2)
    for (let i = layout ? 1 : 2; i > 0; i--) if (read(1)) read(8)
    if (code < 3) read(1)
  }
  if (!kind && blocks !== 6) read(1)
  if (kind === 2 && (blocks === 6 || read(1))) read(6)
  if (read(1) && read(6) > 0 && read(8) & 1) extension = read(8)
  return { places, mode, extension }
}
/** How many samples are in what one block holds. Frames that only add channels to another one don't make it longer. */
function dolbyLength(data: Uint8Array) {
  let count = 0
  for (let at = 0; at + 6 < data.length && data[at] === 0x0b && data[at + 1] === 0x77;) {
    if (data[at + 5] >> 3 <= 10) return count + 1536
    if (data[at + 2] >> 6 !== 1) count += 256 * (data[at + 4] >> 6 === 3 ? 6 : BLOCKS[data[at + 4] >> 4 & 3])
    at += ((data[at + 2] & 7) << 8 | data[at + 3]) * 2 + 2
  }
  return count || 1536
}

const OPUS = [480, 960, 1920, 2880], AAC_RATES = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
function opusLength(frame: Uint8Array) {
  const kind = frame[0] >> 3, length = kind < 12 ? OPUS[kind & 3] : kind < 16 ? [480, 960][kind & 1] : [120, 240, 480, 960][kind & 3], how = frame[0] & 3
  return length * (how === 0 ? 1 : how === 3 ? frame[1] & 63 : 2)
}
const FLAC = [0, 192, 576, 1152, 2304, 4608, 0, 0, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768]
function flacLength(frame: Uint8Array) {
  const code = frame[2] >> 4
  if (code !== 6 && code !== 7) return FLAC[code]
  let at = 5
  for (let lead = frame[4]; lead & 0x40 && frame[4] & 0x80; lead <<= 1) at++
  return (code === 6 ? frame[at] : frame[at] << 8 | frame[at + 1]) + 1
}

/** Which speakers sound is for, by FFmpeg's name for them and in its order: left, right, middle, bass, both sides, and the back of the room. Those above come last: both in front, then both at the back. */
const LAYOUTS: Record<string, string> = { '2.1': 'lr-', '3.0': 'lrm', '3.1': 'lrm-', '4.0': 'lrmb', quad: 'lrLR', '4.1': 'lrm-b', '5.0': 'lrmLR', '5.1': 'lrm-LR', '6.0': 'lrmbLR', '6.1': 'lrm-bLR', '7.0': 'lrmLRLR', '7.1': 'lrm-LRLR', '7.1.4': 'lrm-LRLRtuTU' }, USUAL = ['3.0', '4.0', '5.0', '5.1', '6.1', '7.1'], HALF = Math.SQRT1_2
/** The name can be missing, or be for another part of the sound with less in it. Then it's what as many channels are most often. */
export const placesOf = (count: number, layout = '') => { const named = LAYOUTS[layout.replace(/\(.*/, '')]; return named?.length === count ? named : count > 8 ? LAYOUTS['7.1.4'].slice(0, count) : LAYOUTS[USUAL[count - 3]] ?? '' }
/** Packed sound has one arrangement for each number of channels. Any other goes into a larger one, and this is where each speaker of that gets its sound from. */
const INTO: Record<string, (number | null)[]> = { 'lr-': [0, 1, null, 2, null, null], 'lrm-': [0, 1, 2, 3, null, null], lrmb: [0, 1, 2, 3, 3], 'lrm-b': [0, 1, 2, 3, 4, 4], lrmbLR: [0, 1, 2, null, 3, 4, 5], lrmLRLR: [0, 1, 2, null, 3, 4, 5, 6] }
export function arranged(channels: Float32Array[], places: string): Float32Array[] {
  const into = INTO[places]
  return into ? into.map((from, _, all) => (from == null ? new Float32Array(channels[0].length) : all.filter((one) => one === from).length > 1 ? channels[from].map((value) => value * HALF) : channels[from])) : channels
}
/** How loud a speaker is in each of the channels that it's mixed into. */
type Parts = Record<number, number>
/** Adds channels up into `count` of them. Even all at once they don't get louder than one. */
function mixed(channels: Float32Array[], parts: Parts[], count: number): Float32Array[] {
  const ways = [...Array(count).keys()], room = 1 / Math.max(...ways.map((way) => parts.reduce((sum, one) => sum + (one[way] ?? 0), 0)))
  return ways.map((way) => {
    const out = new Float32Array(channels[0].length)
    parts.forEach((one, j) => { const part = (one[way] ?? 0) * room; if (part) for (let i = 0; i < out.length; i++) out[i] += channels[j][i] * part })
    return out
  })
}
const TWO: Record<string, Parts> = { l: { 0: 1 }, r: { 1: 1 }, m: { 0: HALF, 1: HALF }, b: { 0: 0.5, 1: 0.5 }, L: { 0: HALF }, R: { 1: HALF }, '-': {}, t: { 0: HALF }, u: { 1: HALF }, T: { 0: 0.5 }, U: { 1: 0.5 } }
const SIX: Record<string, Parts> = { l: { 0: 1 }, r: { 1: 1 }, m: { 2: 1 }, '-': { 3: 1 }, L: { 4: 1 }, R: { 5: 1 }, b: { 4: HALF, 5: HALF }, t: { 0: HALF }, u: { 1: HALF }, T: { 4: 0.5 }, U: { 5: 0.5 } }
const ABOVE: Record<string, Parts> = { t: { 0: HALF }, u: { 1: HALF }, T: { 4: HALF }, U: { 5: HALF } }
/** Mixes every channel into two, the way films are heard on headphones. */
export const toStereo = (channels: Float32Array[], places = placesOf(channels.length)) => mixed(channels, [...places].map((one) => TWO[one]), 2)
/** Mixes the back of the room into the sides. With two of each, the back is named first. */
const toSix = (channels: Float32Array[], places: string) => mixed(channels, [...places].map((one, i) => (places.includes(one, i + 1) ? Object.fromEntries(Object.entries(SIX[one]).map(([way, part]) => [way, part * HALF])) : SIX[one])), 6)
/** Mixes what's above into what's below it. */
const toEight = (channels: Float32Array[], places: string) => mixed(channels, [...places].map((one, i) => ABOVE[one] ?? { [i]: 1 }), 8)
/** Sound in no more channels than someone wants, and in an arrangement that can be packed, which more than eight can't be. DTS:X has twelve. */
export function fitted(channels: Float32Array[], places: string, most: number): Float32Array[] {
  if (most < 6 && channels.length > most) return toStereo(channels, places)
  const all = arranged(channels, places)
  return all.length <= Math.min(8, most) ? all : most < 8 ? toSix(channels, places) : toEight(channels, places)
}
/** Sound as numbers from -1 to 1, with a list for every channel. */
export function unravel({ pcmData, format, channels, sampleCount }: Decoded): Float32Array[] {
  const isApart = format.endsWith('-planar'), kind = format.replace('-planar', ''), from = kind === 's16' ? new Int16Array(pcmData) : kind === 's32' ? new Int32Array(pcmData) : new Float32Array(pcmData), by = kind === 's16' ? 1 / 32768 : kind === 's32' ? 1 / 2147483648 : 1
  return Array.from({ length: channels }, (_, channel) => { const out = new Float32Array(sampleCount); for (let i = 0; i < sampleCount; i++) out[i] = from[isApart ? channel * sampleCount + i : i * channels + channel] * by; return out })
}

class Decoding implements Sound {
  readonly type = PACKED
  private kind: Kind | null = null
  private clock: Clock | null = null
  private from = 0
  private rate = 0
  private channels = 0
  private place = 0
  private held: { lists: Float32Array[]; count: number; at: number } | null = null
  private turn = 0
  private last: Promise<void>
  private packets: Packet[] = []
  private since: number | null = null

  constructor(private readonly decoder: Decoder, codec: string, /** How long one packet is, or 0. */ private readonly length: number, private readonly most: number, private readonly layout: string | undefined, private readonly done: Done, private readonly failed: (problem: Error) => void) { this.last = decoder.init(codec); this.last.catch(failed) }

  push(frames: Uint8Array[], time: number) {
    this.packets.push(...frames.map((data, i) => ({ data, time: i ? this.length ? time + i * this.length : null : time })))
    this.since ??= time
    // TrueHD comes in more than a thousand tiny packets a second.
    if (this.packets.length >= 24 || frames[0].length > 700 || time - this.since > 0.03) this.send()
  }
  private send() {
    if (!this.packets.length) return
    const { packets, turn } = this
    this.packets = []
    this.since = null
    this.last = this.last.then(async () => { if (turn !== this.turn) return; const found = await this.decoder.decode(packets); if (turn === this.turn) this.take(found) }).catch(this.failed)
  }
  private take(found: Decoded[]) {
    for (const one of found) {
      if (!one.sampleCount || (one.pts == null && !this.clock)) continue
      const all = unravel(one), places = placesOf(all.length, this.layout), lists = fitted(all, places, this.most)
      // A film can begin with the simple half of its sound, and have the rest of the channels or twice the rate from the next packet on.
      if (this.rate !== one.sampleRate || this.channels !== lists.length) {
        this.give()
        if (this.clock && this.rate !== one.sampleRate) this.clock = new Clock(one.sampleRate, this.clock.end)
        this.rate = one.sampleRate
        this.channels = lists.length
        this.kind = flacKind(about(this.rate, this.channels), this.rate, this.channels)
      }
      const clock = this.clock ??= new Clock(this.rate, this.from), { at, gap } = clock.at(one.pts)
      // Only what goes on where the last one ended can go into the same frame.
      if (this.held && this.held.at + this.held.count !== at) this.give()
      this.hush(at - gap, gap)
      this.held = this.held ? { at: this.held.at, count: this.held.count + one.sampleCount, lists: this.held.lists.map((list, i) => { const both = new Float32Array(list.length + lists[i].length); both.set(list); both.set(lists[i], list.length); return both }) } : { at, count: one.sampleCount, lists }
      clock.pass(one.sampleCount)
      if (this.held.count >= 1536) this.give()
    }
  }
  private hush(at: number, count: number) {
    for (let left = count; left > 0; left -= MOST) this.held = { at: at + count - left, count: Math.min(left, MOST), lists: Array.from({ length: this.channels }, () => new Float32Array(Math.min(left, MOST))) }, this.give()
  }
  private give() {
    const { held, rate } = this
    if (!held) return
    this.held = null
    const all = held.lists.map((list) => { const out = new Int16Array(list.length); for (let i = 0; i < list.length; i++) out[i] = Math.max(-32768, Math.min(32767, Math.round(list[i] * 32767))); return out }), samples: Sample[] = []
    for (let from = 0; from < held.count; from += MOST) {
      const part = all.map((list) => list.subarray(from, from + MOST)), duration = part[0].length
      samples.push({ data: pack(part, this.place, rate), at: held.at + from, duration, shift: 0, isKey: true })
      this.place += duration
    }
    this.done(samples, this.kind!)
  }
  rest(to: number) {
    this.send()
    const { turn } = this
    this.last = this.last.then(() => {
      if (turn !== this.turn) return
      this.give()
      const from = this.clock?.end ?? this.from, samples = silence(QUIET, from, to)
      if (!samples.length) return
      // Firefox can stumble over a jump from one kind to another, so it stays the same wherever that's possible.
      if (this.kind) { const at = Math.round(from * this.rate); this.hush(at, Math.round(to * this.rate) - at); this.clock = new Clock(this.rate, to); return }
      this.done(samples, QUIET.kind)
      this.clock = null
      this.from = from + samples.length * QUIET.length / QUIET.kind.scale
    }).catch(this.failed)
  }
  async finish() { this.send(); const { turn } = this; await this.last; if (turn === this.turn) this.give() }
  reset(from: number) { this.turn++; this.packets = []; this.since = null; this.held = null; this.clock = null; this.from = from; this.last = this.last.then(() => this.decoder.reset()).catch(this.failed) }
  close() { this.turn++; this.decoder.close() }
}

/** Which speakers each part of the sound is for can be spelled out in a file, but browsers only take the arrangements that have a number. The parts themselves are the same, so what's spelled out is replaced by its number. */
export function numbered(setup: Uint8Array, /** Eight speakers have two numbers. Seven once stood for more of them in front, and Apple still takes it that way and wants twelve. Others only know seven. */ eight: number): Uint8Array {
  // Only the usual kind, with nothing special about it.
  if (setup[0] >> 3 !== 2 || (setup[0] & 7) << 1 === 14 || setup[1] & 2) return setup
  const layout = setup[1] >> 3 & 15
  if (layout) return (layout === 7 || layout === 12) && layout !== eight ? Uint8Array.of(setup[0], setup[1] & 0x87 | eight << 3) : setup
  let at = 16
  const next = (bits: number) => { let n = 0; for (; bits > 0; bits--, at++) n = n << 1 | (setup[at >> 3] ?? 0) >> 7 - (at & 7) & 1; return n }
  next(10)
  const speakers = next(4) + next(4) + next(4), deep = next(2)
  next(7)
  // Notes on how to mix it into fewer channels.
  for (const bits of [4, 4, 3]) if (next(1)) next(bits)
  let parts = ''
  for (let i = 0; i < speakers; i++) { parts += next(1) ? 'p' : 's'; next(4) }
  const number = ({ s: 1, p: 2, sp: 3, sps: 4, spp: 5, spp1: 6, sppp1: eight } as Record<string, number>)[parts + (deep || '')]
  return number ? Uint8Array.of(setup[0], setup[1] & 0x87 | number << 3) : setup
}

interface Wish { /** Whether the browser takes this kind of sound. */ takes: (type: string) => boolean; /** The most channels someone wants. */ most: number; /** FFmpeg's name for the speakers that it's for. */ layout?: string; decoder: (name: DecoderName) => Decoder; done: Done; failed: (problem: Error) => void }
/** Gives null when neither the browser nor anything here can play it. */
export function soundOf(track: Track, { takes, most, layout, decoder, done, failed }: Wish): Sound | null {
  const { codec, setup, channels } = track
  if (/^A_AAC/.test(codec) && setup && setup.length > 1) {
    const place = (setup[0] & 7) << 1 | setup[1] >> 7, rate = place === 15 ? track.rate : AAC_RATES[place], length = setup[1] & 4 && setup[0] >> 3 === 2 ? 960 : 1024
    if (!rate) return null
    const kind = aacKind(isFirefox ? setup : numbered(setup, isWebKit ? 12 : 7), rate, channels, track.outputRate > rate * 1.5)
    return takes(kind.type) ? new Passing(kind.type, () => kind, () => length, done, NOTHING[channels] ? { kind, frame: Uint8Array.from(NOTHING[channels]), length } : QUIET) : null
  }
  if (/^A_OPUS/.test(codec) && setup && setup.length > 18) { const kind = opusKind(setup, channels); return takes(kind.type) ? new Passing(kind.type, () => kind, opusLength, done) : null }
  if (/^A_FLAC/.test(codec) && setup && setup.length >= 42) {
    const inside = setup.subarray(8, 42), rate = inside[10] << 12 | inside[11] << 4 | inside[12] >> 4, bits = ((inside[12] & 1) << 4 | inside[13] >> 4) + 1
    return takes(PACKED) ? new Passing(PACKED, () => flacKind(inside, rate, channels, bits), flacLength, done) : null
  }
  const own = /^A_AC3/.test(codec) ? 'audio/mp4; codecs="ac-3"' : /^A_EAC3/.test(codec) ? 'audio/mp4; codecs="ec-3"' : null
  if (own && takes(own)) return new Passing(own, dolby, dolbyLength, done)
  const found = DECODERS.find(([name]) => name.test(codec))
  return found && takes(PACKED) ? new Decoding(decoder(found[1]), found[2], track.frame, most, layout, done, failed) : null
}
