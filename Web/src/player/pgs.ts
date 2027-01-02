// The subtitles of discs, which are pictures. They're read while they arrive, and each is unpacked just before it's due.
import { dvdMomentsOf, inTurn, lookOf } from './dvd'
import { keepDrawing, layer, place } from './overlay'
import type { Rect, Renderer, RendererOptions } from './renderer'

/** One picture on the screen: an object, or a part cut out of it, and where it goes. */
interface Part { id: number; x: number; y: number; cut?: Rect }
/** A picture as the disc has it. It can be in several pieces. */
interface Packed { id: number; width: number; height: number; pieces: Uint8Array[] }
/** All that a moment brings. What it doesn't bring itself comes from the ones before it, back to the last that stands by itself. */
export interface Moment { time: number; /** How long it stays at least, where the file says so. */ duration: number; number: number; width: number; height: number; standsAlone: boolean; palette: number; parts: Part[]; palettes: { id: number; entries: Uint8Array }[]; objects: Packed[]; /** A picture that needs nothing but itself. */ draw?: () => Picture[] }
export interface Picture extends Rect { pixels: Uint8ClampedArray<ArrayBuffer> }
/** The whole of what's shown, and the size of the screen that it was made for. */
export interface Screen { width: number; height: number; pictures: Picture[] }

const PALETTE = 0x14, OBJECT = 0x15, SCREEN = 0x16, END = 0x80
const HEADER = 13

/** Takes a .sup file in pieces of any size. It keeps the pictures packed, which is about as much as the file is large. */
export class Reader {
  readonly moments: Moment[] = []
  /** Whether anything came that isn't from such a file. */
  isDamaged = false
  private rest = new Uint8Array(0)
  private now: Moment | null = null

  add(chunk: Uint8Array) {
    let data = chunk
    if (this.rest.length) { data = new Uint8Array(this.rest.length + chunk.length); data.set(this.rest); data.set(chunk, this.rest.length) }
    let at = 0
    while (at + HEADER <= data.length) {
      // "PG", the time, another time that nobody uses, the kind and the length.
      if (data[at] !== 0x50 || data[at + 1] !== 0x47) { this.isDamaged = true; at++; continue }
      const from = at + HEADER, to = from + two(data, at + 11)
      if (to > data.length) break
      this.take(data[at + 10], data.subarray(from, to), (two(data, at + 2) * 65536 + two(data, at + 4)) / 90000)
      at = to
    }
    this.rest = data.slice(at)
  }

  /** The file has ended, maybe in the middle of a moment. */
  end() { if (this.now) this.moments.push(this.now); this.now = null }

  take(kind: number, data: Uint8Array, time: number) {
    if (kind === SCREEN) { this.end(); if (data.length >= 11) this.now = screenOf(data, time) }
    else if (!this.now) return
    else if (kind === END) this.end()
    else if (kind === PALETTE) { if (data.length > 2) this.now.palettes.push({ id: data[0], entries: data.subarray(2) }) }
    else if (kind === OBJECT && data.length > 4) {
      const id = two(data, 0), isFirst = data[3] & 0x80
      if (!isFirst) this.now.objects.findLast((one) => one.id === id)?.pieces.push(data.subarray(4))
      else if (data.length >= 11) this.now.objects.push({ id, width: two(data, 7), height: two(data, 9), pieces: [data.subarray(11)] })
    }
    // What's left are the windows, the areas that a disc player clears. Everything on the screen is listed anew each time, so there's nothing to clear here.
  }
}

/** Reads what a video's file has for one moment, which is the same without "PG" and the times. */
export function momentsOf({ time, duration, data }: { time: number; duration: number; data: Uint8Array }): Moment[] {
  const reader = new Reader()
  for (let at = 0; at + 3 <= data.length;) { const to = at + 3 + two(data, at + 1); reader.take(data[at], data.subarray(at + 3, to), time); at = to }
  reader.end()
  return reader.moments.map((one) => ({ ...one, duration }))
}

const two = (data: Uint8Array, at: number) => data[at] * 256 + data[at + 1]

function screenOf(data: Uint8Array, time: number): Moment {
  const parts: Part[] = []
  for (let left = data[10], at = 11; left > 0 && at + 8 <= data.length; left--) {
    const part: Part = { id: two(data, at), x: two(data, at + 4), y: two(data, at + 6) }, isCut = data[at + 3] & 0x80
    if (isCut && at + 16 <= data.length) part.cut = { x: two(data, at + 8), y: two(data, at + 10), width: two(data, at + 12), height: two(data, at + 14) }
    parts.push(part)
    at += isCut ? 16 : 8
  }
  return { time, duration: 0, number: two(data, 5), width: two(data, 0), height: two(data, 2), standsAlone: (data[7] & 0xc0) !== 0, palette: data[9], parts, palettes: [], objects: [] }
}

/** The last moment that has begun, or -1. */
export function momentAt(moments: Moment[], time: number) {
  let from = 0, to = moments.length
  while (from < to) { const middle = (from + to) >> 1; if (moments[middle].time <= time) from = middle + 1; else to = middle }
  return from - 1
}

/** How many moments further another one is, by the numbers that they have. A few files give all of them the same one. */
const between = (one: Moment, next: Moment) => (next.number - one.number) & 0xffff
const isMissing = (one: Moment, next: Moment) => between(one, next) > 1 || (between(one, next) === 0 && next.time - one.time > 20)

/** Unpacked pictures that may be needed again right away, because only their colours change while they fade. */
export type Unpacked = Map<Packed, Uint8Array>

/** What's on the screen from that moment on. `hasGaps` says that some of the moments may not be here, so that one isn't put together from what belongs to another. */
export function screenAt(moments: Moment[], index: number, { unpacked = new Map(), hasGaps = false }: { unpacked?: Unpacked; hasGaps?: boolean } = {}): Screen {
  const { width, height, palette, parts, draw } = moments[index], pictures: Picture[] = [], used = new Set<Packed>()
  if (draw) return { width, height, pictures: draw() }
  let start = index
  while (start > 0 && !moments[start].standsAlone && !(hasGaps && isMissing(moments[start - 1], moments[start]))) start--
  const past = parts.length ? moments.slice(start, index + 1) : [], colors = new Uint32Array(256)
  let hasColors = false
  for (const { palettes } of past) for (const { id, entries } of palettes) if (id === palette) { mix(colors, entries, height); hasColors = true }
  for (const part of hasColors ? parts : []) {
    const packed = past.findLast(({ objects }) => objects.some(({ id }) => id === part.id))?.objects.findLast(({ id }) => id === part.id)
    // A picture larger than its screen is a broken one, and could ask for any amount of memory.
    if (!packed || packed.width > width || packed.height > height) continue
    let dots = unpacked.get(packed)
    if (!dots) unpacked.set(packed, dots = unpack(packed))
    used.add(packed)
    const x = Math.min(part.cut?.x ?? 0, packed.width), y = Math.min(part.cut?.y ?? 0, packed.height)
    const wide = Math.min(part.cut?.width ?? packed.width, packed.width - x), high = Math.min(part.cut?.height ?? packed.height, packed.height - y)
    if (!wide || !high) continue
    const pixels = new Uint32Array(wide * high)
    for (let row = 0, to = 0; row < high; row++) for (let from = (y + row) * packed.width + x, last = from + wide; from < last;) pixels[to++] = colors[dots[from++]]
    pictures.push({ x: part.x, y: part.y, width: wide, height: high, pixels: new Uint8ClampedArray(pixels.buffer) })
  }
  for (const packed of unpacked.keys()) if (!used.has(packed)) unpacked.delete(packed)
  return { width, height, pictures }
}

/** Puts entries of a palette into the colours. Those of small screens are stored in the way of old. */
function mix(colors: Uint32Array, entries: Uint8Array, height: number) {
  const [red, green, greenToo, blue] = height > 576 ? [1.793, 0.533, 0.213, 2.112] : [1.596, 0.813, 0.391, 2.018]
  const byte = (value: number) => Math.max(0, Math.min(255, Math.round(value)))
  for (let at = 0; at + 5 <= entries.length; at += 5) {
    const light = 1.164 * (entries[at + 1] - 16), cr = entries[at + 2] - 128, cb = entries[at + 3] - 128
    colors[entries[at]] = (byte(light + red * cr) | byte(light - green * cr - greenToo * cb) << 8 | byte(light + blue * cb) << 16 | entries[at + 4] << 24) >>> 0
  }
}

/** Runs of one colour, line by line, each colour being a place in the palette. */
function unpack({ width, height, pieces }: Packed) {
  const dots = new Uint8Array(width * height)
  let data = pieces[0]
  if (pieces.length > 1) {
    data = new Uint8Array(pieces.reduce((sum, piece) => sum + piece.length, 0))
    let to = 0
    for (const piece of pieces) { data.set(piece, to); to += piece.length }
  }
  for (let at = 0, x = 0, line = 0; at < data.length && line < dots.length;) {
    let color = data[at++], run = 1
    if (!color) {
      const kind = data[at++]
      if (!kind) { x = 0; line += width; continue }
      run = kind & 0x3f
      if (kind & 0x40) run = run * 256 + data[at++]
      if (kind & 0x80) color = data[at++]
    }
    const next = Math.min(width, x + run)
    if (color) { if (next - x === 1) dots[line + x] = color; else dots.fill(color, line + x, line + next) }
    x = next
  }
  return dots
}

/** Where a picture goes. The screen it was made for is as high as the video and centred on it, also when black bars were cut off the video, so that it's always whole. */
export function placeOf({ x, y, width, height }: Rect, screen: { width: number; height: number }, box: Rect): Rect {
  const down = box.height / screen.height
  // The dots of old discs aren't square, and the video is as wide as they are.
  const across = screen.width === 720 && screen.height <= 576 ? box.width / screen.width : down
  return { x: box.x + (box.width - screen.width * across) / 2 + x * across, y: box.y + y * down, width: width * across, height: height * down }
}

/** Reads the file, going on where it broke off if it did. The server can take long to get subtitles out of a large file for the first time. */
async function read(url: string, signal: AbortSignal, take: (chunk: Uint8Array) => void) {
  let had = 0
  for (let turn = 1; ; turn++) {
    try {
      const answer = await fetch(url, { signal })
      if (!answer.ok) throw Object.assign(new Error(`The server answered ${answer.status}`), { isFinal: answer.status < 500 })
      const reader = answer.body!.getReader()
      for (let at = 0; ;) {
        const { done, value } = await reader.read()
        if (done) return
        const known = Math.min(value.length, had - at)
        at += value.length
        if (known < value.length) { take(value.subarray(known)); had = at; turn = 1 }
      }
    } catch (error) {
      if (signal.aborted || turn === 4 || (error as { isFinal?: boolean }).isFinal) throw error
      await new Promise((resume) => setTimeout(resume, turn * 2000))
    }
  }
}

/** Move the whole group together so two lines and their outlines stay aligned. */
export function secondOffset(pictures: { y: number }[], height: number) {
  return pictures.length ? Math.min(0, Math.round(height * 0.08) - Math.min(...pictures.map((one) => one.y))) : 0
}

/** Doesn't wait for the file, so whatever goes wrong goes to `onFailure`. */
export async function openPgs({ url, embedded, isSecond, host, box, time, isMoving, onFailure }: RendererOptions): Promise<Renderer> {
  const over = layer(host), reader = new Reader(), blocks = new WeakMap<object, Moment[]>(), unpacked: Unpacked = new Map(), stop = new AbortController()
  let moments = reader.moments, version = -1, isWhole = false, shown: Moment | null = null, look = ''
  let ready: { of: Moment; width: number; height: number; pictures: { rect: Rect; canvas: HTMLCanvasElement }[] } | null = null

  const dvd = embedded?.kind === 'dvd' ? lookOf(embedded.setup) : null
  const gather = () => {
    if (!embedded || embedded.version() === version) return
    version = embedded.version()
    moments = embedded.blocks().flatMap((block) => { if (!blocks.has(block)) blocks.set(block, dvd ? dvdMomentsOf(block, dvd) : momentsOf(block)); return blocks.get(block)! })
    if (dvd) moments = inTurn(moments)
    // What came may be a part of what's shown already.
    ready = null
    look = ''
  }
  const prepare = (index: number) => {
    const of = moments[index]
    if (ready?.of === of) return ready
    const { width, height, pictures } = screenAt(moments, index, { unpacked, hasGaps: !!embedded })
    const offset = isSecond ? secondOffset(pictures, height) : 0
    return ready = { of, width, height, pictures: pictures.map(({ pixels, ...rect }) => {
      const canvas = Object.assign(document.createElement('canvas'), { width: rect.width, height: rect.height })
      canvas.getContext('2d')!.putImageData(new ImageData(pixels, rect.width, rect.height), 0, 0)
      return { rect: { ...rect, y: rect.y + offset }, canvas }
    }) }
  }
  /** What's shown now. Where the end of it may not be here yet, it only counts for as long as one usually stays. */
  const current = (index: number, now: number) => {
    const moment = moments[index], next = moments[index + 1]
    const isSure = embedded ? !!next && !!moment && between(moment, next) === 1 : !!next || isWhole
    return moment?.parts.length && (isSure || now - moment.time < Math.max(10, moment.duration)) ? moment : null
  }
  const draw = () => {
    if (!host.isConnected) return destroy()
    gather()
    const now = time(), index = momentAt(moments, now), next = moments[index + 1], moment = current(index, now), area = box()
    const nowLook = moment ? [area.x, area.y, area.width, area.height, devicePixelRatio].join() : 'nothing'
    if (moment !== shown || nowLook !== look) {
      shown = moment
      look = nowLook
      over.replaceChildren(...(moment && area.width > 0 && area.height > 0 ? paint(prepare(index), area) : []))
    }
    if (next?.parts.length && isMoving() && next.time - now < 0.5) prepare(index + 1)
  }
  const paint = ({ width, height, pictures }: ReturnType<typeof prepare>, area: Rect) => pictures.map(({ rect, canvas }) => {
    const made = document.createElement('canvas')
    Object.assign(made, place(made, placeOf(rect, { width, height }, area)))
    const context = made.getContext('2d')!
    context.imageSmoothingQuality = 'high'
    context.drawImage(canvas, 0, 0, made.width, made.height)
    return made
  })
  const drawing = keepDrawing(isMoving, draw)
  function destroy() { stop.abort(); drawing.stop(); over.remove() }

  if (!embedded) read(url, stop.signal, (chunk) => reader.add(chunk)).then(() => {
    reader.end()
    isWhole = true
    if (reader.isDamaged && !moments.length) throw new Error("These aren't a disc's subtitles")
    drawing.now()
  }).catch((error) => { if (stop.signal.aborted) return; destroy(); onFailure(error) })
  return { refresh: drawing.now, destroy }
}
