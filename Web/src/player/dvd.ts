// The subtitles of DVDs, which are pictures in four colours. Each says for itself how long it stays.
import type { Moment, Picture } from './pgs'

/** What the file says once for all of them. */
export interface Look { width: number; height: number; colors: number[] }
const TICK = 1024 / 90000
const two = (data: Uint8Array, at: number) => data[at] * 256 + data[at + 1]
/** How much of what's under it the four colours cover together. */
const amount = (cover: number) => (cover >> 12) + (cover >> 8 & 15) + (cover >> 4 & 15) + (cover & 15)

/** Reads the lines of text that go with a DVD's subtitles: how large its screen is, and the sixteen colours. */
export function lookOf(setup: Uint8Array | null): Look {
  const text = setup ? new TextDecoder().decode(setup) : '', size = /^\s*size:\s*(\d+)\s*x\s*(\d+)/im.exec(text), palette = /^\s*palette:\s*([0-9a-f, \t]+)/im.exec(text)?.[1].split(',').map((one) => parseInt(one.trim(), 16)).filter((one) => !Number.isNaN(one)) ?? []
  // Without any, light letters with a dark edge can always be read. The colours are kept the way a canvas has them.
  const colors = Array.from({ length: 16 }, (_, i) => palette[i] ?? (palette.length ? 0 : (i * 17) * 0x010101))
  return { width: Number(size?.[1]) || 720, height: Number(size?.[2]) || 480, colors: colors.map((one) => (one >> 16 & 255) | (one & 0xff00) | (one & 255) << 16) }
}

/** What one part of the file brings: a picture, and the end of it where that's known. */
export function dvdMomentsOf({ time, duration, data }: { time: number; duration: number; data: Uint8Array }, { width, height, colors }: Look): Moment[] {
  let begins = 0, ends = 0, tint: number | null = null, cover: number | null = null, area: { x: number; y: number; width: number; height: number } | null = null, lines: [number, number] | null = null
  const length = Math.min(two(data, 0) || data.length, data.length)
  for (let at = two(data, 2), last = -1; at > last && at + 4 <= length;) {
    const due = two(data, at) * TICK, next = two(data, at + 2)
    last = at
    for (let to = at + 4; to < length;) {
      const command = data[to++]
      if (command === 0 || command === 1) { if (command) begins = due } else if (command === 2) ends = due
      // Later ones only fade it in or out, and it's meant to look the way it does when it covers the most.
      else if (command === 3) { tint ??= two(data, to); to += 2 } else if (command === 4) { const next = two(data, to); if (cover == null || amount(next) > amount(cover)) cover = next; to += 2 }
      else if (command === 5) { const x = data[to] << 4 | data[to + 1] >> 4, y = data[to + 3] << 4 | data[to + 4] >> 4; area = { x, y, width: ((data[to + 1] & 15) << 8 | data[to + 2]) - x + 1, height: ((data[to + 4] & 15) << 8 | data[to + 5]) - y + 1 }; to += 6 }
      else if (command === 6) { lines = [two(data, to), two(data, to + 2)]; to += 4 } else if (command === 7) to += two(data, to) || length
      else break
    }
    at = next
  }
  const shared = { duration: 0, width, height, standsAlone: true, palette: 0, palettes: [], objects: [] }
  if (!area || !lines || area.width < 1 || area.height < 1 || area.width > 4096 || area.height > 2304) return [{ ...shared, time, number: 0, parts: [] }]
  const place = area, from = lines, end = ends > begins ? ends : duration
  const draw = (): Picture[] => {
    const pixels = new Uint32Array(place.width * place.height)
    // Each kind of dot has a colour of the sixteen, and says how much of it covers the picture.
    const dots = [0, 4, 8, 12].map((shift) => (((cover ?? 0xfff0) >> shift & 15) * 17 << 24 | colors[(tint ?? 0x3210) >> shift & 15]) >>> 0)
    for (const field of [0, 1]) unpack(data.subarray(0, length), from[field], pixels, place.width, field, dots)
    return [{ ...place, pixels: new Uint8ClampedArray(pixels.buffer) }]
  }
  const shows: Moment = { ...shared, time: time + begins, duration: Math.max(0, end - begins), number: 0, parts: [{ id: 0, x: place.x, y: place.y }], draw }
  return end > begins ? [shows, { ...shared, time: time + end, number: 1, parts: [] }] : [shows]
}

/** Every other line, as runs of one kind of dot. A run takes one to four halves of a byte. */
function unpack(data: Uint8Array, start: number, pixels: Uint32Array, width: number, first: number, dots: number[]) {
  let at = start * 2
  const half = () => { const byte = data[at >> 1] ?? 0; return at++ & 1 ? byte & 15 : byte >> 4 }
  for (let line = first * width; line < pixels.length && at < data.length * 2; line += width * 2) {
    for (let x = 0; x < width;) {
      let run = half()
      for (let least = 4; run < least && least <= 64; least *= 4) run = run << 4 | half()
      const next = run < 4 ? width : Math.min(width, x + (run >> 2))
      pixels.fill(dots[run & 3], line + x, line + next)
      x = next
    }
    at += at & 1
  }
}

/** Puts them in a row. One that begins ends the one before it, so an end that comes later has no meaning any more. */
export const inTurn = (all: Moment[]) => all.filter((one, i) => one.parts.length || !all[i + 1] || all[i + 1].time > one.time)

/** Standalone VobSub. Each picture can span several DVD packets. The matching
 * .idx, when selected too, supplies the original colours, size and timing. */
export function vobSub(file: Uint8Array, setup: Uint8Array | null) {
  const blocks: { time: number; duration: number; data: Uint8Array }[] = []
  const times = new Map<number, number>()
  if (setup) {
    const index = new TextDecoder().decode(setup)
    for (const match of index.matchAll(/^timestamp:\s*(\d+):(\d+):(\d+):(\d+),\s*filepos:\s*([0-9a-f]+)/gim)) {
      times.set(parseInt(match[5], 16), Number(match[1]) * 3600 + Number(match[2]) * 60 + Number(match[3]) + Number(match[4]) / 1000)
    }
  }
  let stream: number | undefined, packet: Uint8Array | undefined, copied = 0, time = 0, pack = 0
  for (let at = 0; at + 9 <= file.length;) {
    if (file[at] !== 0 || file[at + 1] !== 0 || file[at + 2] !== 1) { at++; continue }
    const kind = file[at + 3]
    if (kind === 0xba) { pack = at; at += 14 + (file[at + 13] & 7); continue }
    if (kind !== 0xbd) { at++; continue }
    const start = at + 9, end = at + 6 + two(file, at + 4), header = file[at + 8], id = file[start + header]
    const stamp = (file[at + 7] & 128) && header >= 5
    at = end
    if (start + header >= end || end > file.length || id < 0x20 || id > 0x3f) continue
    stream ??= id
    if (id !== stream) continue
    const bytes = file.subarray(start + header + 1, end)
    if (stamp) {
      const pts = (file[start] >> 1 & 7) * 2 ** 30 + (two(file, start + 1) >> 1) * 2 ** 15 + (two(file, start + 3) >> 1)
      time = times.get(pack) ?? pts / 90000
      const size = two(bytes, 0)
      copied = 0
      packet = size >= 4 ? new Uint8Array(size) : undefined
    }
    if (!packet) continue
    const part = bytes.subarray(0, packet.length - copied)
    packet.set(part, copied)
    copied += part.length
    if (copied === packet.length) { blocks.push({ time, duration: 0, data: packet }); packet = undefined }
  }
  if (!blocks.length) throw Error('No DVD subtitles')
  blocks.sort((a, b) => a.time - b.time)
  return { kind: 'dvd' as const, setup, blocks: () => blocks, version: () => 1 }
}
