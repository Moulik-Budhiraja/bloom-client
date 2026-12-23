// Draws the subtitles of Blu-rays, which are pictures.

export class PGS {
  constructor() { this.objects = {}; this.palettes = {} }

  /** Whether a set of segments stands by itself, without what came before. */
  static isStart(data) { return data[0] === 0x16 && (data[10] & 0xc0) !== 0 }

  /** Takes the segments of one moment, and gives `{ width, height, parts }`, or null when nothing is shown. */
  read(data) {
    let composition = null
    for (let at = 0; at + 3 <= data.length;) {
      const type = data[at], size = data[at + 1] * 256 + data[at + 2], from = at + 3, to = Math.min(data.length, from + size)
      if (type === 0x16) composition = this.composition(data, from)
      else if (type === 0x14) this.palette(data, from, to)
      else if (type === 0x15) this.object(data, from, to)
      at = to
    }
    if (!composition || !composition.objects.length) return null
    const colors = this.palettes[composition.palette]
    if (!colors) return null
    const parts = []
    for (const one of composition.objects) {
      const object = this.objects[one.id]
      if (!object || !object.isWhole) continue
      const pixels = unpack(object, colors)
      parts.push(one.crop ? cut(pixels, object, one) : { x: one.x, y: one.y, width: object.width, height: object.height, pixels })
    }
    return parts.length ? { width: composition.width, height: composition.height, parts } : null
  }

  composition(d, at) {
    const two = (i) => d[at + i] * 256 + d[at + i + 1]
    if (d[at + 7] & 0x80) { this.objects = {}; this.palettes = {} }
    const result = { width: two(0), height: two(2), palette: d[at + 9], objects: [] }
    for (let i = 0, p = 11; i < d[at + 10]; i++) {
      const one = { id: two(p), x: two(p + 4), y: two(p + 6) }
      if (d[at + p + 3] & 0x80) { one.crop = { x: two(p + 8), y: two(p + 10), width: two(p + 12), height: two(p + 14) }; p += 16 } else p += 8
      result.objects.push(one)
    }
    return result
  }

  palette(d, from, to) {
    const colors = this.palettes[d[from]] = this.palettes[d[from]] || new Uint8Array(1024)
    for (let i = from + 2; i + 5 <= to; i += 5) {
      const y = 1.164 * (d[i + 1] - 16), cr = d[i + 2] - 128, cb = d[i + 3] - 128, at = d[i] * 4, byte = (n) => Math.max(0, Math.min(255, Math.round(n)))
      colors[at] = byte(y + 1.793 * cr); colors[at + 1] = byte(y - 0.533 * cr - 0.213 * cb); colors[at + 2] = byte(y + 2.112 * cb); colors[at + 3] = d[i + 4]
    }
  }

  object(d, from, to) {
    const id = d[from] * 256 + d[from + 1], flags = d[from + 3]
    if (flags & 0x80) this.objects[id] = { width: d[from + 7] * 256 + d[from + 8], height: d[from + 9] * 256 + d[from + 10], pieces: [d.subarray(from + 11, to)], isWhole: false }
    else if (this.objects[id]) this.objects[id].pieces.push(d.subarray(from + 4, to))
    if (this.objects[id] && flags & 0x40) this.objects[id].isWhole = true
  }
}

/** Runs of one colour, line by line. */
function unpack({ width, height, pieces }, colors) {
  const pixels = new Uint8ClampedArray(width * height * 4), d = new Uint8Array(pieces.reduce((n, x) => n + x.length, 0))
  let place = 0
  for (const piece of pieces) { d.set(piece, place); place += piece.length }
  let x = 0, y = 0
  for (let i = 0; i < d.length && y < height;) {
    let color = d[i++], run = 1
    if (color === 0) {
      const flags = d[i++]
      if (!flags) { x = 0; y++; continue }
      run = flags & 0x3f
      if (flags & 0x40) run = run * 256 + d[i++]
      if (flags & 0x80) color = d[i++]
    }
    const c = color * 4
    if (colors[c + 3]) for (let n = 0; n < run && x + n < width; n++) { const p = (y * width + x + n) * 4; pixels[p] = colors[c]; pixels[p + 1] = colors[c + 1]; pixels[p + 2] = colors[c + 2]; pixels[p + 3] = colors[c + 3] }
    x += run
  }
  return pixels
}
function cut(pixels, object, { x, y, crop }) {
  const result = new Uint8ClampedArray(crop.width * crop.height * 4)
  for (let row = 0; row < crop.height; row++) { const from = ((crop.y + row) * object.width + crop.x) * 4; result.set(pixels.subarray(from, from + crop.width * 4), row * crop.width * 4) }
  return { x, y, width: crop.width, height: crop.height, pixels: result }
}
