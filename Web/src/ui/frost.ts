// The art behind a title's page: a tiny blurred copy of it to lie under the text, and how bright it is where the back arrow goes.
import { idle } from '../state/idle'
import { addressOf } from './blurhash'

/** How much of the art is covered once the page has moved this far. Everything is, after a bit more than half its height. It starts and ends gently. */
export function frostAt(scrolled: number, height: number): number {
  const way = Math.min(1, Math.max(0, scrolled / Math.max(1, height * 0.6)))
  return Math.round(way * way * (3 - 2 * way) * 100) / 100
}

interface Box { x: number; y: number; width: number; height: number }
/** Which part of a picture is seen at a spot, as fractions of the picture, when it fills a frame and is cut off evenly at its sides. */
export function partAt(spot: Box, frame: { width: number; height: number }, picture: { width: number; height: number }): Box {
  if (!(picture.width > 0 && picture.height > 0 && frame.width > 0 && frame.height > 0)) return { x: 0, y: 0, width: 0, height: 0 }
  const scale = Math.max(frame.width / picture.width, frame.height / picture.height), width = picture.width * scale, height = picture.height * scale
  return { x: (spot.x + (width - frame.width) / 2) / width, y: (spot.y + (height - frame.height) / 2) / height, width: spot.width / width, height: spot.height / height }
}

/** Averages every pixel with its neighbours along one direction. A few times over it's as smooth as a real blur. */
export function smear(from: Float32Array, to: Float32Array, length: number, lines: number, along: number, across: number, reach: number) {
  const share = 1 / (2 * reach + 1)
  for (let line = 0; line < lines; line++) {
    for (let channel = 0; channel < 3; channel++) {
      const at = (i: number) => from[(line * across + Math.min(length - 1, Math.max(0, i)) * along) * 3 + channel]
      let sum = 0
      for (let i = -reach; i <= reach; i++) sum += at(i)
      for (let i = 0; i < length; i++) { to[(line * across + i * along) * 3 + channel] = sum * share; sum += at(i + reach + 1) - at(i - reach) }
    }
  }
}

export interface Frost { url: string; /** The average brightness of a part of the art, from 0 to 1. */ brightness: (part: Box) => number }
const made = new Map<string, Frost>(), making = new Map<string, Promise<Frost | null>>()
export function clearFrost() { made.clear(); making.clear() }
export const knownFrost = (url: string | null) => (url ? made.get(url) ?? null : null)
/** The frost for a picture, which is made once. Nothing when it can't be read. */
export function frostOf(url: string): Promise<Frost | null> {
  const known = made.get(url), running = making.get(url)
  if (known || running) return running ?? Promise.resolve(known!)
  const job = (async () => {
    // The page that it's for is just opening, and that goes first.
    const small = await smallOf(url), fresh = await new Promise<Frost | null>((resolve) => idle(() => resolve(makeFrost(small))))
    return fresh
  })().catch(() => null)
  making.set(url, job)
  job.then((fresh) => {
    if (making.get(url) !== job) return
    making.delete(url)
    if (fresh) { made.set(url, fresh); if (made.size > 40) made.delete(made.keys().next().value!) }
  })
  return job
}
const WIDTH = 96
/** The server makes pictures in the format that's asked for. This one it has just made, and the browser's own copy stays as it is. */
const PICTURE: RequestInit = { headers: { Accept: 'image/webp,image/*,*/*;q=0.8' }, cache: 'no-store' }
type Small = HTMLImageElement | ImageBitmap
/** A picture that's ready to be drawn small. Browsers can unpack and shrink a file beside the page, but not an image, which would hold the page up for a tenth of a second. */
async function smallOf(url: string): Promise<Small> {
  const isOurs = new URL(url, location.href).origin === location.origin
  if (isOurs) try { return await createImageBitmap(await (await fetch(url, PICTURE)).blob(), { resizeWidth: WIDTH, resizeQuality: 'high' }) } catch { /* Then as an image. */ }
  const image = new Image()
  image.crossOrigin = 'anonymous'
  image.src = url
  // Safari can say that a picture is ready before there's anything to draw. The second time it's true.
  await image.decode(); await image.decode()
  return image
}
/** What system glass on a Mac does to a picture: a wide blur, stronger colours, and dark enough for light text. */
function makeFrost(image: Small): Frost | null {
  const [across, down] = 'naturalWidth' in image ? [image.naturalWidth, image.naturalHeight] : [image.width, image.height], width = WIDTH, height = Math.max(8, Math.round(WIDTH * down / across)), canvas = document.createElement('canvas')
  canvas.width = width; canvas.height = height
  const context = canvas.getContext('2d', { willReadFrequently: true })
  if (!context) return null
  context.imageSmoothingQuality = 'high'
  let data: ImageData
  // A picture from somewhere else can be shown, but not read.
  try { context.drawImage(image, 0, 0, width, height); data = context.getImageData(0, 0, width, height) } catch { return null }
  const plain = data.data.slice()
  let now = new Float32Array(width * height * 3), other = new Float32Array(now.length)
  for (let i = 0; i < width * height; i++) for (let c = 0; c < 3; c++) now[i * 3 + c] = plain[i * 4 + c]
  for (let round = 0; round < 3; round++) { smear(now, other, width, height, 1, width, 3); smear(other, now, height, width, width, 1, 3) }
  for (let i = 0; i < width * height; i++) {
    const [r, g, b] = [now[i * 3], now[i * 3 + 1], now[i * 3 + 2]], gray = 0.2126 * r + 0.7152 * g + 0.0722 * b
    // The brighter the art, the more it's held back.
    const tint = 0.6 + 0.14 * (gray / 255)
    for (let c = 0; c < 3; c++) data.data[i * 4 + c] = Math.min(255, Math.max(0, gray + ([r, g, b][c] - gray) * 1.55)) * (1 - tint) + [24, 25, 27][c] * tint
    data.data[i * 4 + 3] = 255
  }
  return {
    url: addressOf(data.data, width, height),
    brightness: (part) => {
      const x = Math.max(0, Math.floor(part.x * width)), y = Math.max(0, Math.floor(part.y * height)), right = Math.min(width, Math.max(x + 1, Math.ceil((part.x + part.width) * width))), bottom = Math.min(height, Math.max(y + 1, Math.ceil((part.y + part.height) * height)))
      let sum = 0, count = 0
      for (let row = y; row < bottom; row++) for (let column = x; column < right; column++) { const i = (row * width + column) * 4; sum += (0.2126 * plain[i] + 0.7152 * plain[i + 1] + 0.0722 * plain[i + 2]) / 255; count++ }
      return count ? sum / count : 0
    },
  }
}
