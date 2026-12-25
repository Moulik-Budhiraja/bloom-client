// The few colours a picture is described by, drawn small and stretched until the picture itself is in.
const CHARACTERS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~'
const number = (text: string) => { let value = 0; for (const one of text) value = value * 83 + CHARACTERS.indexOf(one); return value }
const linear = (value: number) => { const x = value / 255; return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4 }
const byte = (value: number) => { const x = Math.max(0, Math.min(1, value)); return Math.round((x <= 0.0031308 ? x * 12.92 : 1.055 * x ** (1 / 2.4) - 0.055) * 255) }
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
  const pixels = new Uint8ClampedArray(width * height * 4)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    let r = 0, g = 0, b = 0
    for (let j = 0; j < down; j++) for (let i = 0; i < across; i++) {
      const basis = Math.cos(Math.PI * x * i / width) * Math.cos(Math.PI * y * j / height), color = colors[i + j * across]
      r += color[0] * basis; g += color[1] * basis; b += color[2] * basis
    }
    const at = 4 * (x + y * width)
    pixels[at] = byte(r); pixels[at + 1] = byte(g); pixels[at + 2] = byte(b); pixels[at + 3] = 255
  }
  return pixels
}

const SMALL = 20, LARGE = 96
const drawn = new Map<string, string>()
export function blurUrl(hash: string | undefined): string | null {
  if (!hash) return null
  const known = drawn.get(hash)
  if (known !== undefined) return known || null
  let url = ''
  const pixels = decode(hash, SMALL, SMALL)
  if (pixels) {
    const canvas = document.createElement('canvas'), whole = document.createElement('canvas'), context = whole.getContext('2d')
    canvas.width = canvas.height = SMALL; whole.width = whole.height = LARGE
    canvas.getContext('2d')?.putImageData(new ImageData(pixels, SMALL, SMALL), 0, 0)
    // Stretched over a whole screen from so few pixels, the edges between them would show.
    if (context) { context.imageSmoothingQuality = 'high'; context.drawImage(canvas, 0, 0, LARGE, LARGE) }
    url = whole.toDataURL('image/jpeg', 0.92)
  }
  drawn.set(hash, url)
  if (drawn.size > 800) drawn.delete(drawn.keys().next().value!)
  return url || null
}
