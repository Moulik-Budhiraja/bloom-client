// The list belongs to one account on one server. Files live in the browser's private file system.
import { computed, effect, signal, untracked } from '@preact/signals'
import type { Client } from '../api/client'
import { audioOf, isAudio, isLookedAt, isVideo, subtitlesOf, title, videoOf } from '../api/item'
import type { Item, MediaSource, Segment } from '../api/types'
import { poster, wide } from '../ui/art'
import { client } from './accounts'
import { directory, optionsFor, originalOf, type Job, type Option, type Size, type Update } from './download-file'
import { addLayer, dropLayer } from './router'

declare const DOWNLOAD_WORKER: string
export const canSave = () => typeof navigator !== 'undefined' && !!navigator.serviceWorker && !!navigator.storage?.getDirectory && !!navigator.locks && typeof indexedDB !== 'undefined'
export interface Download {
  account: string
  item: Item
  file: string
  created: number
  size?: Size
  source?: MediaSource
  type?: string
  total: number
  bytes: number
  progress: number
  complete: boolean
  validator?: string
  paused?: boolean
  error?: string
  retryAt?: number
  cover?: Blob
  segments?: Segment[]
  subtitles?: Record<number, Blob>
  pending?: { at: number; ticks: number }
}
export const downloads = signal<Download[]>([])
export const activeDownload = signal<{ file: string; speed: number } | null>(null)
export const streaming = signal(false)
export function downloadName(items: Item[]) {
  const first = items[0]
  if (items.length === 1) return (first.Type === 'Episode' && first.SeriesName) || title(first)
  if (first?.SeriesName && items.every((one) => one.SeriesName === first.SeriesName)) return first.SeriesName
  if (first?.Album && items.every((one) => one.Album === first.Album)) return first.Album
  return items.length + (items.every(isAudio) ? ' songs' : items.every((one) => one.Type === 'Movie') ? ' movies' : ' downloads')
}
export interface DownloadGroup { title: string; entry: Download; items: Download[] }
/** One transfer per show or album, with each file still cancellable on its own. */
export function downloadGroups(all: Download[]): DownloadGroup[] {
  const groups = new Map<string, Download[]>()
  for (const entry of all) {
    if (entry.complete) continue
    const item = entry.item, key = (item.Type === 'Episode' ? item.SeriesId : item.Type === 'Audio' ? item.AlbumId : undefined) || entry.file
    const items = groups.get(key)
    if (items) items.push(entry); else groups.set(key, [entry])
  }
  return [...groups.values()].map((items) => {
    if (items.length === 1) return { title: title(items[0].item), entry: items[0], items }
    const going = items.filter((one) => !one.error)
    const first = going.find((one) => one.file === activeDownload.peek()?.file) ?? going.find((one) => !one.paused && !one.retryAt) ?? going[0] ?? items[0]
    const total = going.every((one) => one.total) ? going.reduce((sum, one) => sum + one.total, 0) : 0
    const bytes = going.reduce((sum, one) => sum + one.bytes, 0)
    const progress = going.reduce((sum, one) => sum + one.progress * (total ? one.total : 1), 0) / (total || going.length || 1)
    const name = first.item.Type === 'Audio' ? first.item.Album : first.item.SeriesName
    return { title: name || title(first.item), entry: { ...first, total, bytes, progress }, items }
  })
}
export const downloadProgress = computed(() => {
  const loading = downloadGroups(downloads.value).map((one) => one.entry).filter((one) => !one.paused && !one.error)
  return loading.length ? loading.reduce((sum, one) => sum + one.progress, 0) / loading.length : null
})
const byId = computed(() => new Map(downloads.value.map((one) => [one.item.Id, one])))
export const downloadFor = (item: Item) => {
  const entry = byId.value.get(item.Id)
  return entry && entry.account === client.value?.accountKey ? entry : undefined
}
export function savedFile(owner: Client, id: string, version?: string) {
  const entry = byId.peek().get(id)
  if (entry?.complete && entry.account === owner.accountKey && (!version || entry.source?.Id === version)) return entry
}
export async function fileOf(entry: Download) {
  try {
    const handle = await (await directory()).getFileHandle(entry.file)
    const file = await handle.getFile()
    if (file.size === entry.bytes) return file.slice(0, file.size, entry.type)
  } catch (error) { if ((error as Error).name !== 'NotFoundError') throw error }
  const error = 'The file is missing. Download it again.'
  await change(entry, { complete: false, error, bytes: 0, progress: 0, validator: undefined }).then(refresh).catch(() => {})
  throw new Error(error)
}

export function companions(item: Item, all = downloads.peek()) {
  if (!item.SeriesId && !item.AlbumId) return [item]
  const list = all.filter((one) => one.complete && one.item.Type === item.Type && (item.SeriesId ? one.item.SeriesId === item.SeriesId : one.item.AlbumId === item.AlbumId))
    .map((one) => one.item).sort((a, b) => (a.ParentIndexNumber ?? 0) - (b.ParentIndexNumber ?? 0) || (a.IndexNumber ?? 0) - (b.IndexNumber ?? 0))
  return list.some((one) => one.Id === item.Id) ? list : [item]
}

// MARK: The catalogue. A stale writer can't put a removed download back or replace a new copy.
let opening: Promise<IDBDatabase> | undefined
function database() {
  return opening ??= new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open('bloom-downloads', 1)
    request.onupgradeneeded = () => request.result.createObjectStore('files', { keyPath: ['account', 'item.Id'] }).createIndex('account', 'account')
    request.onsuccess = () => resolve(request.result)
    request.onerror = request.onblocked = () => reject(new Error('This browser couldn’t save the download list.'))
  }).catch((error) => { opening = undefined; throw error })
}

async function list(account: string) {
  const store = (await database()).transaction('files').objectStore('files')
  return new Promise<Download[]>((resolve, reject) => {
    const request = store.index('account').getAll(account)
    request.onsuccess = () => resolve(request.result.sort((a, b) => a.created - b.created))
    request.onerror = () => reject(request.error)
  })
}
let changes: BroadcastChannel | undefined
async function change(entry: Download, part: Partial<Download> | 'add' | 'remove', writing = false) {
  const transaction = (await database()).transaction('files', 'readwrite'), store = transaction.objectStore('files')
  const id = [entry.account, entry.item.Id]
  return new Promise<boolean>((resolve, reject) => {
    let changed = false
    const request = store.get(id)
    request.onsuccess = () => {
      const old = request.result as Download | undefined
      if (part === 'add') { if (old) return; store.add(entry) }
      else if (!old || old.file !== entry.file || (writing && old.paused)) return
      else if (part === 'remove') store.delete(id)
      else if ('pending' in part && !part.pending && old.pending?.at !== entry.pending?.at) return
      else store.put({ ...old, ...part })
      changed = true
    }
    transaction.onabort = () => reject(transaction.error || new Error('This browser couldn’t update the download.'))
    transaction.oncomplete = () => {
      if (changed) changes?.postMessage(entry.account)
      resolve(changed)
    }
  })
}

async function erase(entry: Download) {
  if (!await change(entry, 'remove')) return
  if (activeDownload.peek()?.file === entry.file) active?.abort()
  // A different tab may be writing the file until it receives the change.
  await navigator.locks.request('bloom-file-' + entry.file, async () => {
    try { await (await directory()).removeEntry(entry.file) } catch (error) { if ((error as Error).name !== 'NotFoundError') throw error }
  })
}
export async function forgetDownloads(account: string) {
  if (canSave()) await list(account).then((all) => Promise.all(all.map(erase))).catch(() => {})
}

let notify = (_text: string) => {}
let refreshTurn = 0
async function refresh() {
  const owner = client.peek(), mine = ++refreshTurn
  const all = owner ? await list(owner.accountKey) : []
  if (mine !== refreshTurn || owner !== client.peek()) return
  downloads.value = all
  if (activeDownload.peek() && !all.some((one) => one.file === activeDownload.peek()?.file && !one.paused && !one.complete)) active?.abort()
  pump()
}
export async function removeDownload(entry: Download | Download[]) {
  try { await Promise.all((Array.isArray(entry) ? entry : [entry]).map(erase)); await refresh() } catch { notify("The download couldn't be removed.") }
}
export async function pauseDownload(entry: Download | Download[], paused: boolean) {
  try {
    await Promise.all((Array.isArray(entry) ? entry : [entry]).map((one) => change(one, { paused, error: undefined, retryAt: undefined })))
    await refresh()
  } catch { notify("The download couldn't be updated.") }
}
export function rememberDownload(owner: Client, id: string, ticks: number, finished: boolean, said?: Promise<unknown>) {
  const entry = savedFile(owner, id)
  if (!entry || entry.item.Type === 'Audio') return
  const item = { ...entry.item, UserData: { ...entry.item.UserData, PlaybackPositionTicks: finished ? 0 : ticks, LastPlayedDate: new Date().toISOString(), Played: finished || entry.item.UserData?.Played } }
  const pending = { at: Date.now(), ticks }
  const heard = said?.then(() => true, () => false)
  change(entry, { item, pending }).then(async () => {
    await refresh()
    if (await heard) await change({ ...entry, pending }, { pending: undefined })
  }).catch(() => {})
}

/** A newer place from another device wins over an offline viewing. */
export async function sendPlace(owner: Client, entry: Download) {
  if (!entry.pending || entry.account !== owner.accountKey || client.peek() !== owner) return
  const fresh = await owner.item(entry.item.Id)
  if (client.peek() !== owner) return
  const seen = Date.parse(fresh.UserData?.LastPlayedDate ?? '') || 0
  if (seen >= entry.pending.at) return { ...entry.item, UserData: fresh.UserData }
  await owner.post('/Sessions/Playing/Stopped', {}, { ItemId: entry.item.Id, MediaSourceId: entry.source?.Id, PositionTicks: entry.pending.ticks })
  return entry.item
}

async function syncPlaces() {
  const owner = client.peek()
  if (!owner?.token || !navigator.onLine) return
  await navigator.locks.request('bloom-places-' + owner.accountKey, async () => {
    for (const entry of await list(owner.accountKey)) {
      if (!entry.pending || client.peek() !== owner) continue
      const item = await sendPlace(owner, entry).catch(() => null)
      if (item) await change(entry, { item, pending: undefined })
    }
  })
}

// MARK: Saving

interface Choice { owner: Client; items: Item[]; options: Option[]; free?: number }
export const sizeChoice = signal<Choice | null>(null)

async function prepareApp() {
  const registration = await navigator.serviceWorker.register('/bloom/offline.js', { scope: '/' })
  if (registration.active) return
  const installing = registration.installing ?? registration.waiting
  if (!installing) throw new Error('Bloom couldn’t be saved for offline use.')
  await new Promise<void>((resolve, reject) => {
    const check = () => {
      if (installing.state === 'activated') resolve()
      if (installing.state === 'redundant') reject(new Error('Bloom couldn’t be saved for offline use. Check your connection and free space.'))
    }
    installing.addEventListener('statechange', check)
    check()
  })
}

export async function saveOffline(items: Item[], owner: Client) {
  if (!canSave()) throw new Error("This browser can't keep downloads.")
  const fresh = [...new Map(items.filter((one) => isAudio(one) || isVideo(one) || isLookedAt(one)).map((one) => [one.Id, one])).values()].filter((one) => !downloadFor(one))
  if (!fresh.length) throw new Error('Nothing new to download.')
  if (fresh.length === 1) fresh[0] = await owner.item(fresh[0].Id)
  else {
    const ids = fresh.filter((one) => !originalOf(one)).map((one) => one.Id)
    const details = new Map<string, Item>()
    while (ids.length && client.peek() === owner) {
      const result = await owner.items({ ids: ids.splice(0, 80).join(), fields: 'MediaSources,MediaStreams' })
      for (const item of result.Items) details.set(item.Id, item)
    }
    fresh.forEach((item, i) => { fresh[i] = details.get(item.Id) ?? item })
  }
  if (client.peek() !== owner) return
  const storage = await navigator.storage.estimate?.().catch(() => null)
  const free = storage?.quota ? storage.quota - (storage.usage ?? 0) : undefined
  const [original, ...choices] = optionsFor(fresh), options = [original]
  if (choices.length && typeof VideoEncoder !== 'undefined' && typeof AudioEncoder !== 'undefined') {
    const sound = await AudioEncoder.isConfigSupported({ codec: 'mp4a.40.2', numberOfChannels: 2, sampleRate: 48000, bitrate: 160000 }).catch(() => null)
    if (sound?.supported) for (const option of choices) {
      const size = [...option.conversions!.values()].sort((a, b) => b.width * b.height - a.width * a.height)[0]
      const can = await VideoEncoder.isConfigSupported({ codec: size.height > 1080 ? 'avc1.640034' : 'avc1.64002a', width: size.width, height: size.height, bitrate: size.bits, framerate: 30 }).catch(() => null)
      if (can?.supported) options.push(option)
    }
  }
  if (client.peek() !== owner) return
  if (options.length === 1 && fresh.length === 1 && (free == null || original.bytes <= free)) return enqueue(owner, fresh)
  if (!sizeChoice.peek()) addLayer('sizes', () => { sizeChoice.value = null })
  sizeChoice.value = { owner, items: fresh, options, free }
}

export function finishChoice(option?: Choice['options'][number]) {
  const choice = sizeChoice.peek()
  if (!choice) return
  sizeChoice.value = null
  dropLayer('sizes')
  if (option && choice.owner === client.peek()) enqueue(choice.owner, choice.items, option.conversions).catch((error) => notify(error.message))
}

async function enqueue(owner: Client, items: Item[], conversions?: Map<string, Size>) {
  notify('Preparing downloads…')
  await prepareApp()
  for (const item of items) {
    if (owner !== client.peek()) return
    const size = conversions?.get(item.Id)
    await change({ account: owner.accountKey, file: crypto.randomUUID(), created: Date.now(), item, size, bytes: 0, total: size?.bytes ?? originalOf(item)?.Size ?? 0, progress: 0, complete: false }, 'add')
  }
  if (owner !== client.peek()) return
  notify(items.length === 1 ? 'Downloading ' + title(items[0]) : 'Downloading ' + items.length + ' files')
  await refresh()
}

// MARK: One transfer at a time. Another tab can pick up where the last one left off.
let active: AbortController | null = null
let retry = 0
const waiting = (one: Download) => !one.complete && !one.paused && !one.error && (!one.size || !streaming.peek()) && (!one.retryAt || one.retryAt <= Date.now())
function pump() {
  const owner = client.peek()
  clearTimeout(retry)
  if (!owner?.token || active || !navigator.onLine) return
  if (!downloads.peek().some(waiting)) {
    const when = Math.min(...downloads.peek().map((one) => one.retryAt && one.retryAt > Date.now() ? one.retryAt : Infinity))
    if (Number.isFinite(when)) retry = window.setTimeout(pump, Math.max(1, when - Date.now()))
    return
  }
  const stop = active = new AbortController(), account = owner.accountKey
  let failed = false
  navigator.locks.request('bloom-download-' + account, { signal: stop.signal }, async () => {
    const entry = (await list(account)).find(waiting)
    if (!entry || stop.signal.aborted) return
    activeDownload.value = { file: entry.file, speed: 0 }
    await navigator.locks.request('bloom-file-' + entry.file, () => transfer(owner, entry, stop.signal))
  }).catch(() => {
    // If even recording the error failed, don't spin on the same file.
    if (!stop.signal.aborted) {
      failed = true
      notify("Bloom couldn't update downloads. Check your browser storage and reload.")
    }
  }).finally(() => {
    activeDownload.value = null
    active = null
    if (!failed) refresh().catch(() => {})
  })
}

async function attachment(url: string | undefined, signal: AbortSignal) {
  if (!url || signal.aborted) return
  const stop = new AbortController(), abort = () => stop.abort()
  const timeout = setTimeout(abort, 20_000)
  signal.addEventListener('abort', abort, { once: true })
  try {
    const response = await fetch(url, { signal: stop.signal, credentials: 'omit', redirect: 'error' })
    if (!response.ok || !response.body || Number(response.headers.get('Content-Length')) > 16e6) return
    const reader = response.body.getReader(), parts: BlobPart[] = []
    let bytes = 0
    for (;;) {
      const next = await reader.read()
      if (next.done) return new Blob(parts, { type: response.headers.get('Content-Type') ?? '' })
      bytes += next.value.length
      if (bytes > 16e6) return
      parts.push(next.value)
    }
  } catch { /* The film still plays without it. */ }
  finally { clearTimeout(timeout); signal.removeEventListener('abort', abort); abort() }
}

async function transfer(owner: Client, entry: Download, signal: AbortSignal) {
  let worker: Worker | undefined
  try {
    const item = await owner.item(entry.item.Id)
    if (signal.aborted) return
    const original = originalOf(item)
    const source: MediaSource = { Id: item.Id, ...original, SupportsDirectPlay: true, MediaStreams: original?.MediaStreams ?? item.MediaStreams }
    const expected = source.Size
    const sound = audioOf(source).find((one) => one.IsDefault) ?? audioOf(source)[0]
    const job: Job = { file: entry.file, url: new URL(owner.base + '/Items/' + item.Id + '/Download', location.origin).href, authorization: owner.authorization, expected, size: entry.size, audio: sound?.Codec, validator: entry.validator }
    const art = (isAudio(item) ? poster : wide)(item, owner, 400)?.url
    const cover = entry.cover ?? await attachment(art, signal)
    if (signal.aborted || !await change(entry, { item, cover, source, retryAt: undefined }, true)) return
    await refresh()
    const segments = isVideo(item) ? owner.segments(item.Id) : Promise.resolve([])
    let at = Date.now(), bytes = entry.bytes
    worker = new Worker(DOWNLOAD_WORKER, { type: 'module' })
    const result = await new Promise<Extract<Update, { bytes: number }>>((resolve, reject) => {
      const abort = () => reject(new DOMException('Cancelled', 'AbortError'))
      if (signal.aborted) return abort()
      signal.addEventListener('abort', abort, { once: true })
      worker!.onerror = () => reject(new Error("This browser couldn't save the file."))
      worker!.onmessage = ({ data }: MessageEvent<Update>) => {
        if ('error' in data) return reject(data.retry ? new TypeError(data.error) : new Error(data.error))
        if (data.complete) return resolve(data)
        const now = Date.now(), speed = Math.max(0, data.bytes - bytes) * 1000 / Math.max(now - at, 1)
        activeDownload.value = { file: entry.file, speed }
        bytes = data.bytes
        at = now
        change(entry, data, true).then((kept) => {
          if (!kept) return abort()
          downloads.value = downloads.peek().map((one) => one.file === entry.file ? { ...one, ...data } : one)
        }).catch(reject)
      }
      worker!.postMessage(job)
    })
    if (signal.aborted) return
    const subtitles: Record<number, Blob> = {}
    for (const sub of subtitlesOf(source)) {
      if (signal.aborted) return
      if (!sub.IsExternal && !entry.size && /mkv|matroska/i.test(source.Container ?? '')) continue
      const ext = /pgs/i.test(sub.Codec ?? '') ? 'sup' : /ass|ssa/i.test(sub.Codec ?? '') ? 'ass' : 'srt'
      const text = await attachment(owner.mediaUrl(`/Videos/${item.Id}/${source.Id}/Subtitles/${sub.Index}/0/Stream.${ext}`), signal)
      if (text) subtitles[sub.Index] = text
    }
    if (entry.size) {
      const video = { Type: 'Video', AverageFrameRate: videoOf(source)?.AverageFrameRate, Index: 0, Codec: 'h264', Width: entry.size.width, Height: entry.size.height, VideoRange: 'SDR', VideoRangeType: 'SDR', BitDepth: 8, BitRate: entry.size.bits }
      const audio = sound ? [{ ...sound, Index: 1, Codec: 'aac', Channels: 2, ChannelLayout: 'stereo' }] : []
      const subs = subtitlesOf(source).filter((one) => subtitles[one.Index]).map((one) => ({ ...one, IsExternal: true }))
      Object.assign(source, { Container: 'mp4', Size: result.bytes, MediaStreams: [video, ...audio, ...subs], DefaultAudioStreamIndex: sound ? 1 : undefined })
    }
    await change(entry, { ...result, source, segments: await segments, subtitles, retryAt: undefined }, true)
  } catch (error) {
    if (signal.aborted) return
    const retry = error instanceof TypeError || (error as { kind?: string }).kind === 'unreachable'
    const message = (error as Error).name === 'QuotaExceededError' ? 'There isn’t enough space for the download.' : (error as Error).message
    await change(entry, retry ? { retryAt: Date.now() + 20_000 } : { error: message, validator: undefined, retryAt: undefined }, true)
  } finally { worker?.terminate() }
}

export function startDownloads(show: (text: string) => void) {
  if (!canSave()) return
  notify = show
  if (typeof BroadcastChannel !== 'undefined') {
    changes = new BroadcastChannel('bloom-downloads')
    changes.onmessage = ({ data }) => { if (client.peek()?.accountKey === data) refresh().catch(() => {}) }
  }
  addEventListener('online', () => {
    syncPlaces().then(refresh).catch(() => {})
    for (const entry of downloads.peek()) if (entry.retryAt) pauseDownload(entry, false)
    pump()
  })
  effect(() => {
    client.value
    untracked(() => { active?.abort(); downloads.value = []; finishChoice(); refresh().catch(() => {}); syncPlaces().then(refresh).catch(() => {}) })
  })
  effect(() => {
    if (streaming.value && downloads.peek().find((one) => one.file === activeDownload.peek()?.file)?.size) active?.abort()
    else untracked(pump)
  })
}
