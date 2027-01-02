import assert from 'node:assert/strict'
import { test } from 'node:test'
import { dvdMomentsOf, inTurn, lookOf, vobSub } from '../src/player/dvd'
import { momentAt, momentsOf, placeOf, Reader, screenAt, secondOffset } from '../src/player/pgs'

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

// Those of DVDs

const SETUP = new TextEncoder().encode('# VobSub\nsize: 720x576\npalette: 000000, ff8000, ffffff, 336699, 000000, 000000, 000000, 000000, 000000, 000000, 000000, 000000, 000000, 000000, 000000, 000000\n')
/** Four dots wide and three high, at 8, 500. The first and the last line are "clear, orange, orange, white", and the one in between is white. */
function dvd({ stops = 90, more = [] as number[] } = {}) {
  // Runs of one, two and one, and then the rest of a line of one colour.
  const odd = [0x49, 0x60], even = [0x00, 0x02], lines = [...odd, ...odd, ...even], end = 4 + lines.length, first = 4 + 1 + 3 + 3 + 7 + 5 + more.length + 1
  const body = [...lines, ...word(0), ...word(end + first), 1, 3, 0x32, 0x10, 4, 0xff, 0xf0, 5, 0x00, 0x80, 0x0b, 0x1f, 0x41, 0xf6, 6, ...word(4), ...word(8), ...more, 0xff, ...word(stops), ...word(end + first), 2, 0xff]
  return Uint8Array.from([...word(body.length + 4), ...word(end), ...body])
}
test('subtitles of DVDs are drawn in the colours of their file', () => {
  const look = lookOf(SETUP), [shown, gone] = dvdMomentsOf({ time: 10, duration: 5, data: dvd() }, look), { width, height, pictures } = screenAt([shown], 0)
  assert.deepEqual([width, height], [720, 576])
  assert.deepEqual([shown.time, gone.time, gone.parts.length], [10, 10 + 90 * 1024 / 90000, 0])
  const [{ pixels, ...place }] = pictures, line = (y: number) => Array.from({ length: 4 }, (_, x) => [...pixels.slice((y * 4 + x) * 4, (y * 4 + x) * 4 + 4)].map((one) => one.toString(16).padStart(2, '0')).join(''))
  assert.deepEqual(place, { x: 8, y: 500, width: 4, height: 3 })
  assert.deepEqual([line(0), line(2)], [['00000000', 'ff8000ff', 'ff8000ff', 'ffffffff'], ['00000000', 'ff8000ff', 'ff8000ff', 'ffffffff']])
  assert.deepEqual(line(1), new Array(4).fill('ffffffff'))
})
test('a DVD subtitle that fades in looks the way it does in the end', () => {
  // Nothing covers the picture at first, and then twice as much each time.
  const look = lookOf(SETUP), clear = dvd(), at = clear.indexOf(4, 14)
  clear.set([0, 0], at + 1)
  const more = [4, 0x77, 0x70, 4, 0xff, 0xf0, 3, 0x11, 0x11], data = dvd({ more }), from = data.length - clear.length
  assert.equal(from, more.length)
  data.set([0, 0], data.indexOf(4, 14) + 1)
  const [{ pixels }] = screenAt([dvdMomentsOf({ time: 0, duration: 5, data }, look)[0]], 0).pictures
  assert.deepEqual([...pixels.slice(4, 16)], [255, 128, 0, 255, 255, 128, 0, 255, 255, 255, 255, 255])
})
test('a DVD subtitle goes when it says so, when its file does, or when the next one comes', () => {
  const look = lookOf(SETUP), at = (time: number, data = dvd(), duration = 5) => dvdMomentsOf({ time, duration, data }, look)
  assert.deepEqual(at(1, dvd({ stops: 0 })).map((one) => one.time), [1, 6])
  assert.deepEqual(at(1, dvd({ stops: 0 }), 0).map((one) => one.time), [1])
  assert.deepEqual(inTurn([...at(1), ...at(1.5), ...at(9)]).map((one) => [one.time, one.parts.length]).filter(([, parts], i) => i < 2 || parts), [[1, 1], [1.5, 1], [9, 1]])
})
test('a broken DVD subtitle shows nothing', () => {
  const look = lookOf(null)
  assert.equal(look.width, 720)
  assert.ok(look.colors[15] > look.colors[0])
  for (const data of [new Uint8Array(0), Uint8Array.of(0, 9, 0, 4, 1, 2, 3), dvd().slice(0, 14)]) assert.ok(dvdMomentsOf({ time: 1, duration: 1, data }, look).every((one) => !one.parts.length))
  // Lines that go on after the end of it stay empty.
  assert.equal(screenAt(dvdMomentsOf({ time: 1, duration: 1, data: dvd({ more: [6, 0xff, 0xf0, 0xff, 0xf0] }) }, look), 0).pictures[0].pixels.length, 48)
})

test('standalone VobSub joins DVD packets and uses its index for timestamps and colours when selected', () => {
  const picture = dvd()
  const packet = (bytes: Uint8Array, pts: boolean, stream = 0x20) => [
    0, 0, 1, 0xba, ...new Array(10).fill(0),
    0, 0, 1, 0xbd, ...word(4 + (pts ? 5 : 0) + bytes.length), 0x80, pts ? 0x80 : 0, pts ? 5 : 0,
    ...(pts ? [0x21, 0, 5, 0xbf, 0x21] : []), stream, ...bytes,
  ]
  const file = Uint8Array.from([...packet(picture.slice(0, 14), true), ...packet(picture, true, 0x21), ...packet(picture.slice(14), false)])
  const index = new TextEncoder().encode(new TextDecoder().decode(SETUP) + 'timestamp: 00:00:05:625, filepos: 000000000\n')
  const found = vobSub(file, index)
  assert.deepEqual(found.blocks(), [{ time: 5.625, duration: 0, data: picture }])
  const moments = dvdMomentsOf(found.blocks()[0], lookOf(found.setup))
  assert.equal(screenAt(moments, 0).height, 576)
  assert.deepEqual([...screenAt(moments, 0).pictures[0].pixels.slice(4, 8)], [255, 128, 0, 255])
  assert.equal(vobSub(file, null).blocks()[0].time, 1)
  assert.throws(() => vobSub(file.slice(0, -1), index))
})

test('secondary disc subtitles move together above the first track', () => {
  assert.equal(secondOffset([{ y: 900 }, { y: 800 }], 1000), -720)
  assert.equal(secondOffset([{ y: 20 }, { y: 50 }], 1000), 0)
  assert.equal(secondOffset([], 1000), 0)
})
