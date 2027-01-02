// Lines of text with the times they belong to, from the server or from a file that someone opened.
import { TICKS } from '../api/types'

export interface Cue { start: number; end: number; text: string; /** Where a line asks to be: at the top, in the middle, or at the foot like the rest. */ place: 'top' | 'middle' | 'bottom' }
export interface TrackEvents { TrackEvents?: { Text?: string; StartPositionTicks?: number; EndPositionTicks?: number }[] }

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', nbsp: ' ', quot: '"', lrm: '\u200e', rlm: '\u200f', '#39': "'" }
/** Takes out the codes of the formats, and leaves only what's slanted. */
export function clean(text: string): string {
  return text
    // Drawings in ASS are written as numbers, which nobody should read.
    .replace(/\{[^}]*\\p[1-9][^}]*\}[^{]*/g, '').replace(/\{[^}]*\}/g, '')
    .replace(/\\N/g, '\n').replace(/\\n/g, ' ').replace(/\\h/g, ' ').replace(/<br\s*\/?>/gi, '\n').replace(/\r/g, '')
    .replace(/<(?!\/?i>)[^>]*>/gi, '')
    .replace(/&(amp|lt|gt|nbsp|quot|lrm|rlm|#39);/g, (_, name: string) => ENTITIES[name])
    .split('\n').map((line) => line.trim()).filter(Boolean).join('\n')
}
/** ASS counts its nine places like the keys of a number pad, and SRT files borrow that. */
const placeOf = (text: string): Cue['place'] => { const found = /\{[^}]*\\an([1-9])/.exec(text); return !found || Number(found[1]) < 4 ? 'bottom' : Number(found[1]) < 7 ? 'middle' : 'top' }
const inOrder = (cues: Cue[]) => cues.filter((one) => one.text && one.end > one.start).sort((a, b) => a.start - b.start)

export const fromServer = ({ TrackEvents }: TrackEvents) => inOrder((TrackEvents ?? []).map((one) => ({ start: (one.StartPositionTicks ?? 0) / TICKS, end: (one.EndPositionTicks ?? 0) / TICKS, text: clean(one.Text ?? ''), place: placeOf(one.Text ?? '') })))

const seconds = (text: string) => text.trim().split(':').reduce((sum, part) => sum * 60 + Number(part.replace(',', '.')), 0)
/** SRT and VTT differ in little more than a comma. */
export function fromFile(file: string): Cue[] {
  const cues: Cue[] = []
  for (const block of file.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split(/\n{2,}/)) {
    const lines = block.split('\n'), at = lines.findIndex((one) => one.includes('-->'))
    if (at < 0) continue
    const times = /((?:\d+:)?\d+:\d+[.,]\d+)\s*-->\s*((?:\d+:)?\d+:\d+[.,]\d+)(.*)/.exec(lines[at])
    if (!times) continue
    const text = lines.slice(at + 1).join('\n'), line = /\bline:(-?[\d.]+)(%?)/.exec(times[3])
    const place = line ? (line[2] ? (Number(line[1]) < 34 ? 'top' : Number(line[1]) < 67 ? 'middle' : 'bottom') : Number(line[1]) >= 0 && Number(line[1]) < 6 ? 'top' : 'bottom') : placeOf(text)
    cues.push({ start: seconds(times[1]), end: seconds(times[2]), text: clean(text), place })
  }
  return inOrder(cues)
}
/** The words of an ASS file, for when its looks aren't wanted. */
export function fromStyled(file: string): Cue[] {
  let names: string[] = []
  const cues: Cue[] = []
  for (const line of file.slice(Math.max(0, file.search(/^\[Events\]/im))).split(/\r?\n/)) {
    if (/^Format:/i.test(line)) names = line.slice(7).split(',').map((one) => one.trim().toLowerCase())
    if (!/^Dialogue:/i.test(line) || !names.length) continue
    const parts = line.slice(9).split(','), text = parts.slice(names.length - 1).join(','), part = (name: string) => parts[names.indexOf(name)] ?? ''
    cues.push({ start: seconds(part('start')), end: seconds(part('end')), text: clean(text), place: placeOf(text) })
  }
  return inOrder(cues)
}

/** A line that was read out of the video's own file. ASS puts eight fields before the words. */
export function fromBlock(kind: 'text' | 'ass', { time, duration, data }: { time: number; duration: number; data: Uint8Array }): Cue | null {
  const all = new TextDecoder().decode(data).replace(/\0/g, ''), text = kind === 'ass' ? all.split(',').slice(8).join(',') : all, words = clean(text)
  return words ? { start: time, end: time + (duration || 4), text: words, place: placeOf(text) } : null
}

/** What belongs to a moment, and when that changes next. Lines can last longer than those after them, so all that began are looked at. */
export function at(cues: Cue[], time: number, longest = longestOf(cues)): { shown: Cue[]; next: number } {
  let low = 0, high = cues.length
  while (low < high) { const middle = (low + high) >> 1; if (cues[middle].start <= time) low = middle + 1; else high = middle }
  const shown: Cue[] = []
  let next = cues[low]?.start ?? Infinity
  for (let i = low - 1; i >= 0 && cues[i].start > time - longest - 0.001; i--) if (cues[i].end > time) { shown.unshift(cues[i]); next = Math.min(next, cues[i].end) }
  return { shown, next }
}
const lengths = new WeakMap<Cue[], number>()
const longestOf = (cues: Cue[]) => { let known = lengths.get(cues); if (known == null) lengths.set(cues, known = cues.reduce((most, one) => Math.max(most, one.end - one.start), 0)); return known }

/** A .sub text file can count video frames (MicroDVD) or use clock times (SubViewer). */
export function fromSub(file: string, frameRate?: number): Cue[] {
  const lines = file.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split('\n')
  const cues: Cue[] = []
  let fps = frameRate && frameRate > 0 ? frameRate : 25
  for (let i = 0; i < lines.length; i++) {
    const frame = /^\{(\d+)\}\{(\d+)\}(.*)$/.exec(lines[i])
    if (frame) {
      const start = Number(frame[1]), end = Number(frame[2]), text = frame[3]
      if (start === end && start <= 1 && Number(text) > 0) { fps = Number(text); continue }
      cues.push({ start: start / fps, end: end / fps, text: clean(text.replaceAll('|', '\n')), place: placeOf(text) })
      continue
    }
    const times = /^(\d+:\d+:\d+[.,]\d+),\s*(\d+:\d+:\d+[.,]\d+)$/.exec(lines[i].trim())
    if (!times) continue
    const text = lines[++i] ?? ''
    cues.push({ start: seconds(times[1]), end: seconds(times[2]), text: clean(text.replace(/\[br\]/gi, '\n')), place: placeOf(text) })
  }
  return inOrder(cues)
}
