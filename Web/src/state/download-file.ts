// A smaller copy uses the browser's own encoders. Only choices which save space are offered.
import { audioOf, isVideo, rangeLabel, videoOf } from '../api/item'
import { TICKS, type Item, type MediaSource } from '../api/types'

export interface Size { name: string; width: number; height: number; bits: number; bytes: number }
export function sizes(source: MediaSource, duration = source.RunTimeTicks): Size[] {
  const video = videoOf(source), width = video?.Width, height = video?.Height
  if (!width || !height || !duration || video.DvProfile === 5 || video.Rotation || source.IsInfiniteStream || source.IsRemote || !/mp4|mov|mkv|matroska|webm|m4v/i.test(source.Container ?? '')) return []
  const seconds = duration / TICKS, sound = audioOf(source).length ? 160_000 : 0
  return [[2160, 18], [1440, 10], [1080, 6], [720, 3], [480, 1.5]].flatMap(([high, rate], index, all) => {
    const lower = all[index + 1]?.[0] || 0
    if (width <= lower * 16 / 9 * 1.05 && height <= lower * 1.05) return []
    const scale = Math.min(1, high / height, high * 16 / 9 / width)
    const w = Math.round(width * scale / 2) * 2, h = Math.round(height * scale / 2) * 2
    const bits = Math.round(rate * 1e6 * Math.max(.4, w * h / (high * high * 16 / 9)) * ((video.AverageFrameRate ?? 24) > 31 ? 1.4 : 1))
    const bytes = Math.round((bits * 1.03 + sound * 1.3) * seconds / 8)
    if (!w || !h || (source.Size && bytes > source.Size * .9)) return []
    return [{ name: high === 2160 ? '4K' : high + 'p', width: w, height: h, bits, bytes }]
  })
}

export const originalOf = (item: Item) => item.MediaSources?.find((one) => one.Id === item.Id) ?? item.MediaSources?.[0]

export interface Option { name: string; bytes: number; conversions?: Map<string, Size> }
/** In a whole season a file that's already small enough is kept as it is. */
export function optionsFor(items: Item[]): Option[] {
  const originals = items.map(originalOf)
  const total = originals.every((one) => one?.Size) ? originals.reduce((sum, one) => sum + one!.Size!, 0) : 0
  const options: Option[] = [{ name: 'Original', bytes: total }]
  const smaller = new Map<string, Map<string, Size>>()
  let hdr = false
  items.forEach((item, index) => {
    const original = originals[index]
    if (!isVideo(item) || !original) return
    hdr ||= !!rangeLabel(videoOf(original))
    for (const size of sizes(original, item.RunTimeTicks)) {
      const files = smaller.get(size.name) ?? new Map()
      files.set(item.Id, size)
      smaller.set(size.name, files)
    }
  })
  for (const [name, conversions] of smaller) {
    const bytes = total ? items.reduce((sum, one, index) => sum + (conversions.get(one.Id)?.bytes ?? originals[index]!.Size!), 0) : 0
    options.push({ name: name + (hdr ? ' SDR' : ''), bytes, conversions })
  }
  return options.sort((a, b) => b.bytes - a.bytes)
}

export interface Job {
  file: string
  url: string
  authorization: string
  size?: Size
  audio?: string
  expected?: number
  validator?: string
}
export type Update = { bytes: number; total: number; progress: number; validator?: string; type?: string; complete?: boolean } | { error: string; retry: boolean }

/** A partial response must be the rest of this exact file. A 200 is a replacement, never an append. */
export function resume(response: Response, offset: number, expected?: number, validator?: string) {
  const tag = response.headers.get('ETag')
  const next = tag && !tag.startsWith('W/') ? tag : response.headers.get('Last-Modified') || undefined
  const length = Number(response.headers.get('Content-Length'))
  const invalid = new Error('The file changed. Start the download again.')
  if (response.status === 206) {
    const range = /^bytes (\d+)-(\d+)\/(\d+)$/i.exec(response.headers.get('Content-Range') ?? '')
    if (!range || Number(range[1]) !== offset || Number(range[2]) + 1 !== Number(range[3]) || (length && length + offset !== Number(range[3])) || (expected && expected !== Number(range[3])) || (validator && next && validator !== next)) throw invalid
    return { start: offset, total: Number(range[3]), validator: next ?? validator }
  }
  if (response.status !== 200 || (length && expected && length !== expected)) throw invalid
  return { start: 0, total: length || expected || 0, validator: next }
}

export const directory = async () => (await navigator.storage.getDirectory()).getDirectoryHandle('bloom-downloads', { create: true })
