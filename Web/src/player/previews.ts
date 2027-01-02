// The small pictures shown while looking along the timeline: the server's own sheets of them, or the pictures of the chapters.
import { effect, signal } from '@preact/signals'
import { videoOf } from '../api/item'
import { TICKS, type Chapter, type Trickplay } from '../api/types'
import type { Client } from '../api/client'
import { client } from '../state/accounts'
import { engine, localMedia, playback } from './playback'
import { sync } from './syncplay'

/** A part of a larger picture. */
export interface Still { from: ImageBitmap; x: number; y: number; width: number; height: number }
export interface Previews {
  aspect: number
  /** The closest that's here already, to show until the right one is. */
  nearest(time: number): Still | null
  at(time: number): Promise<Still | null>
  /** Gets everything ready before anyone asks, starting close to a place. */
  fill(time: number): void
  close(): void
}

const fetchPicture = (owner: Client, path: string, query: Record<string, string | number | undefined>) => owner.send('GET', path, query, undefined, undefined, 60).then((answer) => answer.blob())

/** Where a moment is among the sheets. */
export function spot(info: Trickplay, time: number) {
  const frame = Math.min(Math.max(0, Math.floor(time * 1000 / Math.max(1, info.Interval))), Math.max(0, info.ThumbnailCount - 1)), perSheet = Math.max(1, info.TileWidth * info.TileHeight)
  return { sheet: Math.floor(frame / perSheet), place: frame % perSheet }
}

/** Sheets of a hundred small pictures, up to a megabyte each. All of them are fetched once a film plays, because a pointer goes through a whole film in a second. A small version of each stays decoded, and whole ones take 20 MB. */
function sheets(owner: Client, id: string, source: string, info: Trickplay): Previews {
  const perSheet = Math.max(1, info.TileWidth * info.TileHeight), count = Math.ceil(Math.max(1, info.ThumbnailCount) / perSheet)
  const packed = new Map<number, Promise<Blob | null>>(), small = new Map<number, ImageBitmap>(), whole = new Map<number, Promise<ImageBitmap | null>>(), ready = new Map<number, ImageBitmap>()
  let isOver = false, isFilling = false
  const cut = (from: ImageBitmap, place: number): Still => {
    const width = from.width / info.TileWidth, height = info.Height * width / Math.max(1, info.Width)
    return { from, x: (place % info.TileWidth) * width, y: Math.floor(place / info.TileWidth) * height, width, height }
  }
  const have = (sheet: number) => {
    const known = packed.get(sheet)
    if (known) return known
    const task = fetchPicture(owner, `/Videos/${id}/Trickplay/${info.Width}/${sheet}.jpg`, { mediaSourceId: source }).then(async (blob) => {
      const tiny = await createImageBitmap(blob, { resizeWidth: Math.max(1, Math.round(info.Width * info.TileWidth / 4)), resizeQuality: 'medium' }).catch(() => null)
      if (tiny) { if (isOver) tiny.close(); else small.set(sheet, tiny) }
      return blob
    }).catch(() => { setTimeout(() => packed.delete(sheet), 3000); return null })
    packed.set(sheet, task)
    return task
  }
  const open = (sheet: number) => {
    const known = whole.get(sheet)
    if (known) { whole.delete(sheet); whole.set(sheet, known); return known }
    const task = have(sheet).then((blob) => (blob && !isOver ? createImageBitmap(blob) : null)).catch(() => null)
    whole.set(sheet, task)
    task.then((made) => { if (!made) { whole.delete(sheet); return } if (isOver || !whole.has(sheet)) made.close(); else ready.set(sheet, made) })
    // The last three stay.
    for (const old of [...whole.keys()].slice(0, -3)) { whole.delete(old); ready.get(old)?.close(); ready.delete(old) }
    return task
  }
  return {
    aspect: info.Width / Math.max(1, info.Height),
    nearest: (time) => { const { sheet, place } = spot(info, time), from = ready.get(sheet) ?? small.get(sheet); return from ? cut(from, place) : null },
    at: async (time) => { const { sheet, place } = spot(info, time), from = await open(sheet); return from && ready.get(sheet) === from ? cut(from, place) : null },
    async fill(time) {
      if (isFilling) return
      isFilling = true
      const here = spot(info, time).sheet
      for (const sheet of [...Array(count).keys()].sort((a, b) => Math.abs(a - here) - Math.abs(b - here))) { if (isOver) return; await have(sheet) }
    },
    close() { isOver = true; for (const one of [...small.values(), ...ready.values()]) one.close(); small.clear(); ready.clear(); whole.clear(); packed.clear() },
  }
}

/** One picture for a whole chapter is better than none. */
function chapterPictures(owner: Client, id: string, chapters: Chapter[], aspect: number): Previews {
  const known = new Map<number, Promise<Still | null>>(), ready = new Map<number, Still>()
  const which = (time: number) => chapters.findLastIndex((one) => (one.StartPositionTicks ?? 0) / TICKS <= time)
  return {
    aspect, fill() {},
    nearest: (time) => ready.get(which(time)) ?? null,
    at(time) {
      const place = which(time), tag = chapters[place]?.ImageTag
      if (!tag) return Promise.resolve(null)
      const task = known.get(place) ?? fetchPicture(owner, `/Items/${id}/Images/Chapter/${place}`, { tag, maxWidth: 480, quality: 90 }).then((blob) => createImageBitmap(blob)).then((from) => { const still = { from, x: 0, y: 0, width: from.width, height: from.height }; ready.set(place, still); return still }, () => { known.delete(place); return null })
      known.set(place, task)
      return task
    },
    close() { for (const one of ready.values()) one.from.close(); ready.clear(); known.clear() },
  }
}

/** Jellyscrub on Jellyfin 10.8 stores an index followed by the JPEG frames. Read only the frame being shown. */
export function bif(data: ArrayBuffer) {
  const view = new DataView(data)
  if (view.byteLength < 80 || view.getUint32(0) !== 0x89424946) return null
  const word = (offset: number) => view.getUint32(offset, true)
  const count = word(12), interval = word(16) || 1000, first = 64 + (count + 1) * 8
  if (!count || first > data.byteLength) return null
  return (time: number) => {
    const index = Math.min(count - 1, Math.max(0, Math.floor(time * 1000 / interval)))
    const start = word(68 + index * 8), end = word(76 + index * 8)
    return start >= first && start < end && end <= data.byteLength ? new Blob([data.slice(start, end)], { type: 'image/jpeg' }) : null
  }
}

async function jellyscrub(owner: Client, id: string, signal: AbortSignal) {
  const path = `/Trickplay/${id}/`
  const manifest = await owner.get<{ WidthResolutions?: number[] }>(path + 'GetManifest', {}, signal)
  const widths = manifest.WidthResolutions?.filter((width) => Number.isInteger(width) && width > 0).sort((a, b) => a - b) ?? []
  const width = widths.find((one) => one >= 320) ?? widths.at(-1)
  if (!width || signal.aborted) return null
  const answer = await owner.send('GET', path + width + '/GetBIF', {}, undefined, signal, 60)
  return bif(await answer.arrayBuffer())
}

/** When there are no sheets, take a frame from the file without moving the player or asking for a transcode. */
function frames(aspect: number, chapters: Previews | null, picture?: (time: number) => Blob | null): Previews {
  const ready = new Map<number, Still>()
  let isOver = false, asked = 0
  return {
    aspect, fill() {},
    nearest: (time) => ready.get(Math.floor(time)) ?? chapters?.nearest(time) ?? null,
    async at(time) {
      const key = Math.floor(time), request = ++asked
      if (ready.has(key)) return ready.get(key)!
      // A fast drag across the whole timeline should never read the whole movie.
      await new Promise((resolve) => setTimeout(resolve, 85))
      if (isOver || request !== asked) return null
      const jpeg = picture?.(time)
      const decoded = jpeg ? await createImageBitmap(jpeg).catch(() => null) : null
      const from = decoded ?? (isOver ? null : await engine.currentFilm?.picture(time))
      if (isOver) { from?.close(); return null }
      if (!from) return chapters?.at(time) ?? null
      const still = { from, x: 0, y: 0, width: from.width, height: from.height }
      ready.get(key)?.from.close()
      ready.set(key, still)
      if (ready.size > 24) { const first = ready.keys().next().value!; ready.get(first)?.from.close(); ready.delete(first) }
      return still
    },
    close() { isOver = true; chapters?.close(); for (const one of ready.values()) one.from.close(); ready.clear() },
  }
}

export const previews = signal<Previews | null>(null)
let followedAt = 0
/** While someone looks for a place and there are no pictures, the video itself goes along, where that costs the server nothing. */
export function follow(time: number) {
  if (previews.value || playback.method.value !== 'DirectPlay' || sync.isActive.value || Date.now() - followedAt < 250) return
  followedAt = Date.now()
  playback.applySeek(time)
}
let madeFor = '', pending: AbortController | undefined
if (typeof document !== 'undefined') effect(() => {
  const owner = client.value, item = playback.item.value, source = playback.source.value
  const saved = localMedia.value, key = playback.isVideo.value && item && source ? `${owner?.accountKey}/${item.Id}/${source.Id}/${saved?.file ?? ''}/${!!item.Trickplay}` : ''
  if (key !== madeFor) { pending?.abort(); previews.peek()?.close(); previews.value = null; madeFor = '' }
  // The film itself comes first: nothing else is read until it's playing.
  if (!key || madeFor === key || !owner || !item || !source || !playback.hasStarted.value || playback.isLive.value) return
  madeFor = key
  const widths = saved || navigator.onLine === false ? [] : Object.values(item.Trickplay?.[source.Id ?? ''] ?? Object.values(item.Trickplay ?? {})[0] ?? {}).sort((a, b) => a.Width - b.Width), best = widths.find((one) => one.Width >= 320) ?? widths.at(-1)
  const picture = videoOf(source), aspect = (picture?.Width ?? 16) / Math.max(1, picture?.Height ?? 9)
  const chapters = !best && navigator.onLine !== false && item.Chapters?.some((one) => one.ImageTag) ? chapterPictures(owner, item.Id, item.Chapters, aspect) : null
  previews.value = best ? sheets(owner, item.Id, source.Id ?? item.Id, best) : engine.currentFilm?.canTakePictures ? frames(aspect, chapters) : chapters
  previews.peek()?.fill(playback.now())
  if (!best && !saved && navigator.onLine !== false && owner.legacy) {
    const stop = pending = new AbortController()
    jellyscrub(owner, item.Id, stop.signal).then((picture) => {
      if (picture && !stop.signal.aborted) previews.value = frames(aspect, previews.peek(), picture)
    }).catch(() => {}) // The plugin is optional. Keep the file or chapter previews.
  }
})
