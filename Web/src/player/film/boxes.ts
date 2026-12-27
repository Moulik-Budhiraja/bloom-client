// Writes pictures and sound the way a browser takes them piece by piece: as an MP4 file that comes in fragments.
import type { Colour, Track } from './matroska'

type Part = Uint8Array | number[] | string
const text = new TextEncoder()
function join(parts: Part[]): Uint8Array<ArrayBuffer> {
  const all = parts.map((one) => (typeof one === 'string' ? text.encode(one) : one)), whole = new Uint8Array(all.reduce((sum, one) => sum + one.length, 0))
  let at = 0
  for (const one of all) { whole.set(one, at); at += one.length }
  return whole
}
const u16 = (n: number) => [n >> 8 & 255, n & 255], u32 = (n: number) => [n >>> 24 & 255, n >>> 16 & 255, n >>> 8 & 255, n & 255]
const none = (count: number) => new Array<number>(count).fill(0)
export function box(name: string, ...parts: Part[]) { const inside = join(parts); return join([u32(inside.length + 8), name, inside]) }
const full = (name: string, version: number, flags: number, ...parts: Part[]) => box(name, [version, flags >> 16 & 255, flags >> 8 & 255, flags & 255], ...parts)

/** What a track is to a browser: the name of its kind, how its time is counted, and how it's described in the file. */
export interface Kind { type: string; scale: number; entry: Uint8Array }

// MARK: Pictures

const hex = (n: number) => n.toString(16).toUpperCase()
const two = (n: number) => n.toString(16).padStart(2, '0')
/** The names that browsers know for what's written in a video's setup. */
export function videoType(codec: string, setup: Uint8Array): string | null {
  if (/AVC/.test(codec)) return `avc1.${two(setup[1])}${two(setup[2])}${two(setup[3])}`
  if (/HEVC/.test(codec)) {
    const [, first] = setup, fits = ((setup[2] << 24 | setup[3] << 16 | setup[4] << 8 | setup[5]) >>> 0), space = ['', 'A', 'B', 'C'][first >> 6]
    let turned = 0
    for (let i = 0; i < 32; i++) if (fits & (1 << i)) turned += 2 ** (31 - i)
    const limits = [...setup.subarray(6, 12)]
    while (limits.length && !limits[limits.length - 1]) limits.pop()
    return [`hvc1.${space}${first & 31}`, hex(turned), `${first & 32 ? 'H' : 'L'}${setup[12]}`, ...limits.map(hex)].join('.')
  }
  if (/AV1/.test(codec)) { const bits = setup[2] & 0x40 ? (setup[2] & 0x20 ? 12 : 10) : 8; return `av01.${setup[1] >> 5}.${String(setup[1] & 31).padStart(2, '0')}${setup[2] & 0x80 ? 'H' : 'M'}.${String(bits).padStart(2, '0')}` }
  return null
}

const colourBox = ({ primaries, transfer, matrix, isFull }: Colour) => box('colr', 'nclx', u16(primaries), u16(transfer), u16(matrix), [isFull ? 0x80 : 0])
/** How bright the screen was that the film was finished on, in the order and the units that MP4 has for it. */
function brightness({ light, mastering }: Colour) {
  const parts: Uint8Array[] = []
  if (mastering) { const [rx, ry, gx, gy, bx, by, wx, wy, most, least] = mastering, spot = (n: number) => u16(Math.round(n * 50000)); parts.push(box('mdcv', ...[gx, gy, bx, by, rx, ry, wx, wy].map(spot), u32(Math.round(most * 10000)), u32(Math.round(least * 10000)))) }
  if (light) parts.push(box('clli', u16(light[0]), u16(light[1])))
  return parts
}

export const VIDEO_SCALE = 90000
export function videoKind(track: Track): Kind | null {
  const { codec, setup, width, height, shape, colour } = track, type = setup && setup.length > 4 ? videoType(codec, setup) : null
  if (!type || !setup || !width || !height) return null
  const [name, inside] = type.startsWith('avc1') ? ['avc1', 'avcC'] : type.startsWith('hvc1') ? ['hvc1', 'hvcC'] : ['av01', 'av1C']
  // How much wider than high one dot is.
  const across = shape[0] * height, down = shape[1] * width, isSquare = !across || !down || Math.abs(across / down - 1) < 0.005
  const known = colour && (colour.primaries !== 2 || colour.transfer !== 2 || colour.matrix !== 2)
  return {
    type: `video/mp4; codecs="${type}"`, scale: VIDEO_SCALE,
    entry: box(name, none(6), u16(1), none(16), u16(width), u16(height), u32(0x480000), u32(0x480000), none(4), u16(1), none(32), u16(24), [255, 255], box(inside, setup), ...(isSquare ? [] : [box('pasp', u32(across), u32(down))]), ...(known ? [colourBox(colour)] : []), ...(colour ? brightness(colour) : [])),
  }
}

// MARK: Sound

const soundEntry = (name: string, channels: number, rate: number, inside: Uint8Array, bits = 16) => box(name, none(6), u16(1), none(8), u16(channels), u16(bits), none(4), u16(rate < 65536 ? rate : 0), u16(0), inside)
const sized = (tag: number, ...parts: Part[]) => { const inside = join(parts); return join([[tag, 0x80, 0x80, 0x80 | inside.length >> 7, inside.length & 127], inside]) }

export function aacKind(setup: Uint8Array, rate: number, channels: number, isDoubled: boolean): Kind {
  const object = setup[0] >> 3
  // Older browsers only believe that the high half of the sound is there when they're told.
  const esds = full('esds', 0, 0, sized(3, u16(1), [0], sized(4, [0x40, 0x15, 0, 0, 0], u32(0), u32(0), sized(5, setup)), sized(6, [2])))
  return { type: `audio/mp4; codecs="mp4a.40.${object === 2 && isDoubled ? 5 : object}"`, scale: rate, entry: soundEntry('mp4a', channels, rate, esds) }
}
export function flacKind(about: Uint8Array, rate: number, channels: number, bits = 16): Kind {
  return { type: 'audio/mp4; codecs="fLaC"', scale: rate, entry: soundEntry('fLaC', channels, rate, full('dfLa', 0, 0, [0x80, 0, 0, about.length], about), bits) }
}
export function opusKind(head: Uint8Array, channels: number): Kind {
  // The same numbers are in both, but the other way around.
  const [, , skip0, skip1, r0, r1, r2, r3, g0, g1] = head.subarray(8)
  return { type: 'audio/mp4; codecs="Opus"', scale: 48000, entry: soundEntry('Opus', channels, 48000, box('dOps', [0, channels, skip1, skip0, r3, r2, r1, r0, g1, g0], head.subarray(18))) }
}
export const dolbyKind = (name: 'ac-3' | 'ec-3', about: number[], rate: number, channels: number): Kind => ({ type: `audio/mp4; codecs="${name}"`, scale: rate, entry: soundEntry(name, channels, rate, box(name === 'ac-3' ? 'dac3' : 'dec3', about)) })

// MARK: The file

const SAME = [u32(0x10000), u32(0), u32(0), u32(0), u32(0x10000), u32(0), u32(0), u32(0), u32(0x40000000)].flat()
/** What comes before everything else. */
export function opening(kind: Kind, track: { width: number; height: number; /** How it's turned, in the numbers that the file has for it. */ turned?: Uint8Array } | null): Uint8Array<ArrayBuffer> {
  const isVideo = !!track
  return join([
    box('ftyp', 'iso5', u32(512), 'iso5iso6mp41'),
    box('moov',
      full('mvhd', 0, 0, none(8), u32(1000), u32(0), u32(0x10000), u16(0x100), none(10), SAME, none(24), u32(2)),
      box('trak',
        full('tkhd', 0, 3, none(8), u32(1), none(4), u32(0), none(8), none(4), u16(isVideo ? 0 : 0x100), none(2), track?.turned ?? SAME, u32((track?.width ?? 0) * 65536), u32((track?.height ?? 0) * 65536)),
        box('mdia',
          full('mdhd', 0, 0, none(8), u32(kind.scale), u32(0), u16(0x55c4), none(2)),
          full('hdlr', 0, 0, none(4), isVideo ? 'vide' : 'soun', none(12), 'Bloom\0'),
          box('minf',
            isVideo ? full('vmhd', 0, 1, none(8)) : full('smhd', 0, 0, none(4)),
            box('dinf', full('dref', 0, 0, u32(1), full('url ', 0, 1))),
            box('stbl', full('stsd', 0, 0, u32(1), kind.entry), full('stts', 0, 0, u32(0)), full('stsc', 0, 0, u32(0)), full('stsz', 0, 0, u32(0), u32(0)), full('stco', 0, 0, u32(0)))))),
      box('mvex', full('trex', 0, 0, u32(1), u32(1), none(12)))),
  ])
}

/** `at` is when it's decoded, and `shift` how much later it's shown. */
export interface Sample { data: Uint8Array; at: number; duration: number; shift: number; isKey: boolean }
/** One fragment, with samples that follow each other. */
export function fragment(count: number, samples: Sample[]): Uint8Array<ArrayBuffer> {
  const total = samples.reduce((sum, one) => sum + one.data.length, 0), head = 8 + 16 + 8 + 16 + 20 + 20 + samples.length * 16, whole = new Uint8Array(head + 8 + total), view = new DataView(whole.buffer)
  let at = 0
  const put = (n: number) => { view.setInt32(at, n | 0); at += 4 }, name = (word: string) => { for (let i = 0; i < 4; i++) whole[at++] = word.charCodeAt(i) }
  put(head); name('moof')
  put(16); name('mfhd'); put(0); put(count)
  put(head - 24); name('traf')
  put(16); name('tfhd'); put(0x020000); put(1)
  put(20); name('tfdt'); put(0x01000000); put(Math.floor(samples[0].at / 2 ** 32)); put(samples[0].at % 2 ** 32)
  // Every sample says how long it is, how large, whether it can be shown by itself, and how much later it's shown.
  put(20 + samples.length * 16); name('trun'); put(0x01000f01); put(samples.length); put(head + 8)
  for (const one of samples) { put(one.duration); put(one.data.length); put(one.isKey ? 0x02000000 : 0x01010000); put(one.shift) }
  put(total + 8); name('mdat')
  for (const one of samples) { whole.set(one.data, at); at += one.data.length }
  return whole
}

/** Puts a time to be decoded on every picture. A Matroska file only says when they're shown, and has them in the order they're decoded in. */
export class Order {
  private waiting: { data: Uint8Array; time: number; isKey: boolean }[] = []
  private times: number[] = []
  private last = -1
  private length = VIDEO_SCALE / 24

  push(data: Uint8Array, seconds: number, isKey: boolean) {
    const time = Math.round(seconds * VIDEO_SCALE)
    this.waiting.push({ data, time, isKey })
    let at = this.times.length
    while (at > 0 && this.times[at - 1] > time) at--
    this.times.splice(at, 0, time)
  }
  /** Those whose time is certain. No encoder in use shows a picture more than four places after the one it's decoded before, and the last few only come once nothing follows. */
  take(isAll = false): Sample[] {
    const ready: Sample[] = []
    while (this.waiting.length > (isAll ? 0 : 5)) {
      const { data, time, isKey } = this.waiting.shift()!, at = Math.max(this.last + 1, this.times.shift()!), next = this.times[0]
      if (next != null && next > at) this.length = next - at
      // Several can have the same time in a film that was cut. Each has to end where the next one begins, or the ones after them come too late.
      ready.push({ data, at, duration: next == null ? Math.round(this.length) : Math.max(1, next - at), shift: time - at, isKey })
      this.last = at
    }
    return ready
  }
}
