// Styled subtitles. libass draws them beside the page, with the fonts that came with the file, and the result lies over the picture.
import type { Answer, Moment, Start } from './ass.worker'
import { keepDrawing, layer, place } from './overlay'
import type { Renderer, RendererOptions } from './renderer'

declare const ASS_WORKER: string

/** More than this costs a lot of time in busy scenes, and nobody sees it. */
const HIGHEST = 2160

/** Gives the renderer once it has read the file and can draw, and fails if that doesn't work out. Only what goes wrong later goes to `onFailure`. */
export function openAss({ url, host, box, frame, time, isMoving, fonts = [], onFailure }: RendererOptions): Promise<Renderer> {
  return new Promise((resolve, reject) => {
    // The worker comes first: a browser that can't have it stops here, with nothing left behind.
    const worker = new Worker(ASS_WORKER, { type: 'module' }), absolute = (address: string) => new URL(address, location.href).href
    const over = layer(host), canvas = over.appendChild(document.createElement('canvas')), shown = canvas.getContext('bitmaprenderer')!
    let isReady = false, isBusy = true, wanted: Moment | null = null, drawn: Moment | null = null, look = '', size = { width: 1, height: 1 }

    const draw = () => {
      if (!host.isConnected) return fail(new Error('Nobody waits for these subtitles anymore'))
      const area = box(), video = frame()
      if (!(area.width > 0 && area.height > 0)) return
      const now = [area.x, area.y, area.width, area.height, devicePixelRatio].join()
      if (now !== look) { look = now; size = place(canvas, area) }
      const scale = Math.min(1, HIGHEST / size.height)
      wanted = { time: Math.max(0, time()), width: Math.round(size.width * scale), height: Math.round(size.height * scale), videoWidth: video.width, videoHeight: video.height }
      send()
    }
    // One at a time: what couldn't be drawn in time is skipped, and the last one always comes through.
    const send = () => {
      if (isBusy || !wanted || (drawn && (Object.keys(wanted) as (keyof Moment)[]).every((key) => wanted![key] === drawn![key]))) return
      isBusy = true
      drawn = wanted
      worker.postMessage(wanted)
    }
    const drawing = keepDrawing(isMoving, draw)
    const destroy = () => { drawing.stop(); worker.terminate(); over.remove() }
    const fail = (error: Error) => { destroy(); if (isReady) onFailure(error); else reject(error) }

    worker.onmessage = ({ data }: MessageEvent<Answer>) => {
      if (data.error) return fail(new Error(data.error))
      if (data.picture !== undefined) shown.transferFromImageBitmap(data.picture)
      if (data.isReady) { isReady = true; resolve({ refresh: drawing.now, destroy }) }
      if (!data.isLate) isBusy = false
      send()
    }
    worker.onerror = (event) => { event.preventDefault(); fail(new Error(event.message || "The part that draws subtitles didn't start")) }
    worker.postMessage({ url: absolute(url), fonts: fonts.map((font) => absolute(font.url)) } satisfies Start)
  })
}
