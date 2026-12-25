// Runs beside the page: reads styled subtitles, and draws the moments that the page asks for.
import load from 'jassub/dist/wasm/jassub-worker.js'
import type { JASSUB, MainModule } from 'jassub/dist/wasm/types.d.ts'
import program from 'jassub/dist/wasm/jassub-worker.wasm'
import standard from 'jassub/dist/default.woff2'
import { COLOR_CONVERSIONS, IDENTITY_MATRIX, LIBASS_YCBCR_MATRIX } from 'jassub/dist/worker/color-conversions.js'
import { Canvas2DRenderer } from 'jassub/dist/worker/renderers/2d-renderer.js'
import { WebGL1Renderer } from 'jassub/dist/worker/renderers/webgl1-renderer.js'
import { WebGL2Renderer } from 'jassub/dist/worker/renderers/webgl2-renderer.js'

export interface Start { url: string; fonts: string[] }
/** What to draw: a time in seconds, the size of the canvas, and the size of the video. */
export interface Moment { time: number; width: number; height: number; videoWidth: number; videoHeight: number }
/** `picture` is null when there's nothing to see, and missing when it's still the one from before. `isLate` marks one that nobody asked for. */
export interface Answer { picture?: ImageBitmap | null; error?: string; isReady?: boolean; isLate?: boolean }

const worker = self as unknown as { HEAPU8RAW: Uint8Array<ArrayBuffer>; onmessage: (event: MessageEvent<Start | Moment>) => void; postMessage(message: Answer, move?: Transferable[]): void }

/** Liberation Sans has the measures of Arial, which most of these files ask for, and letters for Latin, Greek, Cyrillic and Hebrew. */
const FALLBACK = 'liberation sans'
const FOREIGN = /(?![\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}\p{Script=Hebrew}])\p{L}/u

// Finished pictures go to the page, which works in every browser. Not all of them show what a worker draws on a canvas of the page itself.
const canvas = new OffscreenCanvas(1, 1)
let library: MainModule, libass: JASSUB, painter: WebGL2Renderer | WebGL1Renderer | Canvas2DRenderer
let last: Moment | null = null
/** Letters that no font has. libass names each of them once. */
const missing = new Set<string>()

async function get(url: string) {
  for (let turn = 1; ; turn++) {
    const answer = await fetch(url).catch((error) => { if (turn === 3) throw error })
    if (answer?.ok) return answer
    if (turn === 3 || (answer && answer.status < 500)) throw new Error(`The server answered ${answer?.status}`)
    await new Promise((resume) => setTimeout(resume, turn * 2000))
  }
}

/** Starts libass. It would look for its program next to itself, and set aside all the memory that it could ever use, which a phone refuses. Both are asked for before this returns. */
function begin() {
  const { fetch, WebAssembly: { Memory } } = globalThis
  globalThis.fetch = () => fetch(program)
  WebAssembly.Memory = function (wanted: WebAssembly.MemoryDescriptor) { return new Memory({ ...wanted, maximum: Math.min(wanted.maximum!, 16384) }) } as unknown as typeof Memory
  try { return load({ __out: (line: string) => { const letter = /failed to find any fallback with glyph 0x([0-9A-F]+)/i.exec(line); if (letter) missing.add(String.fromCodePoint(parseInt(letter[1], 16))) } }) as Promise<MainModule> } finally { globalThis.fetch = fetch; WebAssembly.Memory = Memory }
}

function addFont(data: ArrayBuffer) {
  const at = library._malloc(data.byteLength) >>> 0
  worker.HEAPU8RAW.set(new Uint8Array(data), at)
  libass.addFont('font', at, data.byteLength)
}

async function start({ url, fonts }: Start) {
  let isLate = false
  // One that doesn't come isn't worth stopping for.
  const coming = fonts.map((font) => get(font).then((answer) => answer.arrayBuffer()).catch(() => null))
  const [text, basic, started] = await Promise.all([get(url).then((answer) => answer.text()), get(standard).then((answer) => answer.arrayBuffer()), begin()])
  library = started
  libass = new library.JASSUB(1, 1, FALLBACK)
  // The page can't have threads, because that takes a page which nothing from elsewhere may be on.
  libass.setThreads(1)
  libass.setMemoryLimits(3000, 128)
  addFont(basic)
  // A file can come with dozens of fonts, and one that takes very long comes in later.
  const added = coming.map((font) => font.then((data) => { if (data) addFont(data); if (data && isLate) { libass.reloadFonts(); repaint() } }).catch(() => {}))
  await Promise.race([Promise.all(added), new Promise((resume) => setTimeout(resume, 8000))])
  isLate = true
  libass.reloadFonts()
  if (!libass.createTrackMem(text)) throw new Error("These aren't styled subtitles")
  if (isUnreadable(text)) throw new Error('There is no font for these subtitles')
  painter = WebGL2Renderer.isSupported(canvas) ?? WebGL1Renderer.isSupported(canvas) ?? new Canvas2DRenderer(canvas)
  canvas.addEventListener('contextrestored', repaint)
  canvas.addEventListener('webglcontextrestored', repaint)
}
const repaint = () => { if (last) answer({ ...draw(last, true), isLate: true }) }

/** Whether a good part of the lines is in a script that none of the fonts have, and would be nothing but boxes. The page can still write those itself, with the fonts of the computer. */
function isUnreadable(text: string) {
  const lines = (text.match(/^Dialogue:.*$/gm) ?? []).map((line) => line.split(',')), wordsOf = (line: string[]) => line.slice(9).join().replace(/\{[^}]*\}/g, '')
  const foreign = lines.filter((line) => FOREIGN.test(wordsOf(line)))
  if (!foreign.length || foreign.length * 20 < lines.length) return false
  const tried = foreign.filter((_, at) => at % Math.ceil(foreign.length / 12) === 0)
  libass.resizeCanvas(640, 360, 640, 360)
  for (const line of tried) { const [hours, minutes, seconds] = line[1].split(':').map(Number); libass.rawRender(hours * 3600 + minutes * 60 + seconds + 0.02, 1) }
  return tried.filter((line) => [...wordsOf(line)].some((letter) => missing.has(letter))).length * 2 > tried.length
}

function draw(moment: Moment, isForced = false): Answer {
  const { time, width, height, videoWidth, videoHeight } = moment
  if (!last || last.width !== width || last.height !== height || last.videoWidth !== videoWidth || last.videoHeight !== videoHeight) {
    libass.resizeCanvas(width, height, videoWidth, videoHeight)
    painter.resizeCanvas(width, height)
    // Colours of old were picked for the way that small videos store theirs, and players show them the way that the video is. Files count on it where a sign has to match the picture.
    const isOld = LIBASS_YCBCR_MATRIX[libass.trackColorSpace] === 'BT.601 TV', isHD = videoHeight > 576 && videoWidth <= 2048
    painter.setColorConversion(isOld && isHD ? new Float32Array(COLOR_CONVERSIONS['BT.601 TV']!['BT.709 TV']!) : IDENTITY_MATRIX)
    isForced = true
  }
  last = moment
  const found = libass.rawRender(time, Number(isForced)) as Int32Array | null
  if (!found) return {}
  const images = []
  for (let at = 0; at < found.length; at += 8) {
    const [w, h, dst_x, dst_y, bitmap, color, stride, cache_id] = found.subarray(at, at + 8)
    images.push({ w, h, dst_x, dst_y, bitmap: bitmap >>> 0, color: color >>> 0, stride, cache_id: cache_id >>> 0 })
  }
  if (!images.length) return { picture: null }
  painter.render(images, worker.HEAPU8RAW)
  return { picture: canvas.transferToImageBitmap() }
}

const answer = (made: Answer) => worker.postMessage(made, made.picture ? [made.picture] : [])
const fail = (error: unknown) => worker.postMessage({ error: String((error as Error)?.message || error || 'The subtitles took too much memory') })
worker.onmessage = async ({ data }) => {
  try {
    if ('url' in data) { await start(data); answer({ isReady: true }) } else answer(draw(data))
  } catch (error) { fail(error) }
}
