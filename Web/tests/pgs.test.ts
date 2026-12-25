import assert from 'node:assert/strict'
import { test } from 'node:test'
import { momentAt, momentsOf, placeOf, Reader, screenAt, type Moment } from '../src/player/pgs'

const word = (value: number) => [value >> 8 & 255, value & 255]
const segment = (kind: number, data: number[]) => [kind, ...word(data.length), ...data]
type Shown = { id?: number; x?: number; y?: number; cut?: number[] }
interface About { time?: number; size?: [number, number]; state?: number; number?: number; palette?: number; shown?: Shown[]; palettes?: Record<number, Record<number, number[]>>; objects?: { id?: number; size: number[]; pieces: number[][] }[] }

/** The segments of one moment, made the way that discs have them. */
function segments({ size = [1920, 1080], state = 0x80, number = 0, palette = 0, shown = [], palettes = {}, objects = [] }: About) {
  const made = [segment(0x16, [...word(size[0]), ...word(size[1]), 0x10, ...word(number), state, 0, palette, shown.length, ...shown.flatMap(({ id = 0, x = 0, y = 0, cut }) => [...word(id), 0, cut ? 0x80 : 0, ...word(x), ...word(y), ...(cut ?? []).flatMap(word)])])]
  made.push(segment(0x17, [1, 0, 0, 0, 0, 0, ...word(size[0]), ...word(size[1])]))
  for (const [id, entries] of Object.entries(palettes)) made.push(segment(0x14, [Number(id), 0, ...Object.entries(entries).flatMap(([at, color]) => [Number(at), ...color])]))
  for (const { id = 0, size: [width, height], pieces } of objects) pieces.forEach((data, at) => {
    const flags = (at ? 0 : 0x80) | (at === pieces.length - 1 ? 0x40 : 0)
    made.push(segment(0x15, [...word(id), 0, flags, ...(at ? [] : [0, 0, 0, ...word(width), ...word(height)]), ...data]))
  })
  return [...made, segment(0x80, [])]
}
function file(moments: About[]) {
  return new Uint8Array(moments.flatMap((one) => { const time = Math.round((one.time ?? 0) * 90000); return segments(one).flatMap((data) => [0x50, 0x47, time >>> 24, time >> 16 & 255, time >> 8 & 255, time & 255, 0, 0, 0, 0, ...data]) }))
}
function read(moments: About[], step = Infinity) {
  const reader = new Reader(), data = file(moments)
  for (let at = 0; at < data.length; at += step) reader.add(data.subarray(at, at + step))
  reader.end()
  return reader.moments
}
const WHITE = [235, 128, 128, 255], RED = [63, 240, 102, 255]
const colorAt = ({ pixels, width }: { pixels: Uint8ClampedArray; width: number }, x: number, y: number) => [...pixels.subarray((y * width + x) * 4, (y * width + x) * 4 + 4)]
/** A row of 1, 2, 2, 0 over a row of 0, 0, 0, 1. */
const SMALL = { size: [4, 2], pieces: [[1, 0, 0x82, 2, 0, 1, 0, 0, 0, 3, 1, 0, 0]] }
const simple: About = { time: 1, shown: [{ x: 100, y: 200 }], palettes: { 0: { 1: WHITE, 2: RED } }, objects: [SMALL] }

test('a picture has its place, its colours and what is clear', () => {
  const { width, height, pictures: [one] } = screenAt(read([simple]), 0)
  assert.deepEqual([width, height, one.x, one.y, one.width, one.height], [1920, 1080, 100, 200, 4, 2])
  assert.deepEqual(colorAt(one, 0, 0), [255, 255, 255, 255])
  assert.deepEqual(colorAt(one, 1, 0), [255, 1, 0, 255])
  assert.deepEqual(colorAt(one, 2, 0), colorAt(one, 1, 0))
  assert.equal(colorAt(one, 3, 0)[3], 0)
  assert.deepEqual([0, 1, 2, 3].map((x) => colorAt(one, x, 1)[3]), [0, 0, 0, 255])
})

test('the colours of small screens are stored in another way', () => {
  const [red] = screenAt(read([{ ...simple, size: [720, 576], palettes: { 0: { 1: [81, 240, 90, 255], 2: RED } } }]), 0).pictures
  assert.deepEqual(colorAt(red, 0, 0).map((value, at) => Math.abs(value - [255, 0, 0, 255][at]) < 3), [true, true, true, true])
})

test('it makes no difference in what pieces a file arrives', () => {
  const moments: About[] = [simple, { time: 3, state: 0 }, { ...simple, time: 40000 }]
  for (const step of [1, 2, 7, 13, 64]) assert.deepEqual(read(moments, step), read(moments))
  assert.deepEqual(read(moments, 5).map((one) => Math.round(one.time)), [1, 3, 40000])
})

test('every length of run is read', () => {
  // 63 of one, 64 clear, 300 of two and 5 clear, in a row of 432.
  const [one] = screenAt(read([{ ...simple, objects: [{ size: [432, 1], pieces: [[0, 0x80 | 63, 1, 0, 0x40, 64, 0, 0xc0 | 1, 44, 2, 0, 5, 0, 0]] }] }]), 0).pictures
  assert.deepEqual([0, 62, 63, 126, 127, 426, 427].map((x) => colorAt(one, x, 0).slice(0, 2).join() + colorAt(one, x, 0)[3]), ['255,255255', '255,255255', '0,00', '0,00', '255,1255', '255,1255', '0,00'])
})

test('a picture can be in several pieces', () => {
  const data = SMALL.pieces[0], split = read([{ ...simple, objects: [{ size: [4, 2], pieces: [data.slice(0, 3), data.slice(3, 4), data.slice(4)] }] }])
  assert.deepEqual(screenAt(split, 0), screenAt(read([simple]), 0))
})

test('a new palette changes the colours of the picture that is there', () => {
  const moments = read([simple, { time: 2, state: 0, shown: [{ x: 100, y: 200 }], palettes: { 0: { 1: [235, 128, 128, 100] } } }]), unpacked = new Map()
  screenAt(moments, 0, { unpacked })
  const [before] = unpacked.values(), [one] = screenAt(moments, 1, { unpacked }).pictures
  assert.deepEqual(colorAt(one, 0, 0), [255, 255, 255, 100])
  assert.deepEqual(colorAt(one, 1, 0), [255, 1, 0, 255])
  assert.equal([...unpacked.values()][0], before)
})

test('several pictures are shown at once, each with its own place', () => {
  const { pictures } = screenAt(read([{ ...simple, shown: [{ id: 0, x: 10, y: 20 }, { id: 7, x: 30, y: 900 }], objects: [SMALL, { id: 7, size: [1, 1], pieces: [[2, 0, 0]] }] }]), 0)
  assert.deepEqual(pictures.map(({ x, y, width }) => [x, y, width]), [[10, 20, 4], [30, 900, 1]])
  assert.deepEqual(colorAt(pictures[1], 0, 0), [255, 1, 0, 255])
})

test('a part can be cut out of a picture, but not more than there is', () => {
  const cut = (...cut: number[]) => screenAt(read([{ ...simple, shown: [{ x: 5, y: 6, cut }] }]), 0).pictures
  const [one] = cut(1, 0, 2, 1)
  assert.deepEqual([one.x, one.y, one.width, one.height], [5, 6, 2, 1])
  assert.deepEqual(colorAt(one, 0, 0), [255, 1, 0, 255])
  assert.deepEqual(cut(3, 1, 50, 50).map(({ width, height }) => [width, height]), [[1, 1]])
  assert.deepEqual(cut(9, 9, 5, 5), [])
})

test('a picture stays until another moment comes, forwards and back', () => {
  const moments = read([simple, { time: 4, state: 0 }, { ...simple, time: 6, shown: [{ x: 1, y: 1 }] }, { time: 7, state: 0, shown: [{ x: 2, y: 2 }] }])
  const at = (time: number) => { const index = momentAt(moments, time); return index < 0 ? null : screenAt(moments, index).pictures.map(({ x }) => x) }
  assert.deepEqual([8, 0.5, 6.5, 3.9, 4, 1, 6].map(at), [[2], null, [1], [100], [], [100], [1]])
})

test('nothing is left of what was before a moment that stands alone', () => {
  const moments = read([simple, { time: 2, state: 0x40, shown: [{}] }, { time: 3, state: 0, shown: [{}], palettes: { 0: { 1: WHITE } } }])
  assert.deepEqual([1, 2].map((index) => screenAt(moments, index).pictures.length), [0, 0])
})

test('broken files give what can be read', () => {
  const good = file([simple]), reader = new Reader()
  reader.add(new Uint8Array([1, 2, 3, 0x50, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9]))
  reader.add(good)
  reader.add(good.subarray(0, 60))
  reader.end()
  assert.equal(reader.isDamaged, true)
  assert.equal(screenAt(reader.moments, 0).pictures.length, 1)
  for (let index = 0; index < reader.moments.length; index++) screenAt(reader.moments, index)
  // Larger than its screen, and one whose lines are too long and too many.
  assert.equal(screenAt(read([{ ...simple, objects: [{ size: [60000, 60000], pieces: [[1]] }] }]), 0).pictures.length, 0)
  const [long] = screenAt(read([{ ...simple, objects: [{ size: [2, 1], pieces: [[0, 0x80 | 9, 1, 0, 0, 1, 1, 0, 0]] }] }]), 0).pictures
  assert.deepEqual([colorAt(long, 0, 0)[3], colorAt(long, 1, 0)[3], long.pixels.length], [255, 255, 8])
  const nothing = new Reader()
  nothing.add(new TextEncoder().encode('<!DOCTYPE html><title>PG Error</title>'))
  nothing.end()
  assert.deepEqual([nothing.isDamaged, nothing.moments.length], [true, 0])
})

test("a video's file has the same without the times", () => {
  const [one] = momentsOf({ time: 1, duration: 2.5, data: new Uint8Array(segments(simple).flat()) }), [same] = read([simple])
  assert.deepEqual({ ...one, duration: 0 }, same)
  assert.equal(one.duration, 2.5)
})

test("a moment isn't put together from what belongs to another, unless nothing is missing", () => {
  const count = (number: number, time: number, hasGaps = true) => screenAt(read([{ ...simple, number: 5 }, { time, state: 0, number, shown: [{ x: 9 }] }]), 1, { hasGaps }).pictures.length
  assert.deepEqual([count(6, 90), count(8, 3), count(5, 3), count(5, 90), count(8, 3, false)], [1, 0, 1, 0, 1])
})

test("a picture goes where it was on the disc's own screen", () => {
  const picture = { x: 860, y: 960, width: 200, height: 54 }, disc = { width: 1920, height: 1080 }
  assert.deepEqual(placeOf(picture, disc, { x: 0, y: 45, width: 1440, height: 810 }), { x: 645, y: 765, width: 150, height: 40.5 })
  // Black bars were cut off the video: it's made as low as the video, and stays in the middle.
  assert.deepEqual(placeOf(picture, disc, { x: 0, y: 0, width: 1920, height: 810 }), { x: 885, y: 720, width: 150, height: 40.5 })
  // The dots of old discs aren't square.
  assert.deepEqual(placeOf({ x: 360, y: 288, width: 72, height: 57.6 }, { width: 720, height: 576 }, { x: 0, y: 0, width: 1024, height: 576 }), { x: 512, y: 288, width: 102.4, height: 57.6 })
})
