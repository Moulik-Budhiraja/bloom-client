// The few colours a picture is described by, drawn small and stretched until the picture itself is in.
const CHARACTERS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~'
const number = (text: string) => { let value = 0; for (const one of text) value = value * 83 + CHARACTERS.indexOf(one); return value }
const linear = (value: number) => { const x = value / 255; return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4 }
/** From light, in steps of a four thousandth, to what a screen is told. */
const bytes = Uint8Array.from({ length: 4097 }, (_, i) => { const x = i / 4096; return Math.round((x <= 0.0031308 ? x * 12.92 : 1.055 * x ** (1 / 2.4) - 0.055) * 255) })
const byte = (value: number) => bytes[value <= 0 ? 0 : value >= 1 ? 4096 : Math.round(value * 4096)]
const signed = (value: number, power: number) => Math.sign(value) * Math.abs(value) ** power

export function decode(hash: string, width: number, height: number): Uint8ClampedArray<ArrayBuffer> | null {
  if (hash.length < 6) return null
  const size = number(hash[0]), across = (size % 9) + 1, down = Math.floor(size / 9) + 1
  if (hash.length !== 4 + 2 * across * down) return null
  const most = (number(hash[1]) + 1) / 166, colors: number[][] = []
  for (let i = 0; i < across * down; i++) {
    if (i === 0) { const value = number(hash.slice(2, 6)); colors.push([linear(value >> 16), linear((value >> 8) & 255), linear(value & 255)]) } else {
      const value = number(hash.slice(4 + i * 2, 6 + i * 2))
      colors.push([signed((Math.floor(value / 361) - 9) / 9, 2) * most, signed((Math.floor(value / 19) % 19 - 9) / 9, 2) * most, signed((value % 19 - 9) / 9, 2) * most])
    }
  }
  const pixels = new Uint8ClampedArray(width * height * 4), waves = (count: number, length: number) => Float64Array.from({ length: count * length }, (_, at) => Math.cos(Math.PI * Math.floor(at / count) * (at % count) / length)), wide = waves(across, width), high = waves(down, height)
  // What a line has in common is worked out once for the whole line.
  const line = new Float64Array(across * 3)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    if (!x) { line.fill(0); for (let j = 0; j < down; j++) for (let i = 0; i < across; i++) for (let c = 0; c < 3; c++) line[i * 3 + c] += colors[i + j * across][c] * high[y * down + j] }
    let r = 0, g = 0, b = 0
    for (let i = 0; i < across; i++) { const basis = wide[x * across + i]; r += line[i * 3] * basis; g += line[i * 3 + 1] * basis; b += line[i * 3 + 2] * basis }
    const at = 4 * (x + y * width)
    pixels[at] = byte(r); pixels[at + 1] = byte(g); pixels[at + 2] = byte(b); pixels[at + 3] = 255
  }
  return pixels
}

/** A picture as an address. It's written here, as the plainest kind of file there is: a canvas on the graphics chip takes many milliseconds to be read, and a page has dozens of these. */
export function addressOf(pixels: Uint8ClampedArray, width: number, height: number): string {
  const line = Math.ceil(width * 3 / 4) * 4, file = new Uint8Array(54 + line * height), view = new DataView(file.buffer)
  file.set([0x42, 0x4d])
  view.setUint32(2, file.length, true); view.setUint32(10, 54, true); view.setUint32(14, 40, true)
  view.setInt32(18, width, true); view.setInt32(22, height, true); view.setUint16(26, 1, true); view.setUint16(28, 24, true)
  // The last line comes first.
  for (let y = 0; y < height; y++) for (let x = 0, to = 54 + (height - 1 - y) * line, from = y * width * 4; x < width; x++, from += 4) { file[to++] = pixels[from + 2]; file[to++] = pixels[from + 1]; file[to++] = pixels[from] }
  let text = ''
  for (let at = 0; at < file.length; at += 8192) text += String.fromCharCode(...file.subarray(at, at + 8192))
  return `data:image/bmp;base64,${btoa(text)}`
}

const drawn = new Map<string, string>()
export function clearBlurs() { drawn.clear() }
/** By itself it's large enough that nobody sees the edges between the dots when it's stretched over a whole screen. */
export function blurUrl(hash: string | undefined, size = 64): string | null {
  if (!hash) return null
  const key = `${size} ${hash}`, known = drawn.get(key)
  if (known !== undefined) return known || null
  const pixels = decode(hash, size, size), url = pixels ? addressOf(pixels, size, size) : ''
  drawn.set(key, url)
  if (drawn.size > 800) drawn.delete(drawn.keys().next().value!)
  return url || null
}
